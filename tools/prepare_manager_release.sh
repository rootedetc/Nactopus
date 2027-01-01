#!/bin/sh
# Local signing only. Never upload the private key to CI.
set -eu
cd "$(dirname "$0")/.."
key=${NACTOPUS_MANAGER_KEY:-"$HOME/.config/nactopus/manager/signing.pem"}
pin=etc/keys/nactopus.pub
version=$(cat VERSION)
python3 - "$key" "$version" <<'PY'
import os, pathlib, stat, sys
sys.path.insert(0, "tools")
from build_release import validate_version, extract_latest_changelog_version
key = pathlib.Path(sys.argv[1])
info = key.lstat()
if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid()
        or info.st_mode & 0o077 or pathlib.Path.cwd() in key.resolve().parents):
    sys.exit("Use an owner-only private key outside this checkout")
if validate_version(sys.argv[2]) != extract_latest_changelog_version():
    sys.exit("VERSION and latest changelog entry disagree")
PY
mkdir -p dist
work=$(mktemp -d dist/.manager.XXXXXXXX)
trap 'rm -rf "$work"' EXIT
base="https://github.com/rootedetc/Nactopus/releases/download/v$version"
for pass in a b; do
    python3 tools/build_release.py "$work/$pass" --url-base "$base" --sign-key "$key" --requires-reinstall
done
diff -r "$work/a" "$work/b"
manifest="$work/a/nactopus-release.json"
openssl dgst -sha256 -verify "$pin" -signature "$manifest.sig" "$manifest"
archive="nactopus-update-$version.tar.gz"
jq -e --arg url "$base/$archive" --arg version "$version" \
    '.version == $version and .url == $url and .requires_reinstall == true' "$manifest" >/dev/null
tar -tzf "$work/a/$archive" | grep -qx REINSTALL_REQUIRED.txt
(cd "$work/a" && printf '%s  %s\n' "$(jq -er .sha256 nactopus-release.json)" "$archive" | shasum -a 256 -c -)
sh tests/test_manager_assets.sh "$work/a"
out=$(mktemp -d "dist/manager-v$version.XXXXXXXX")
mv "$work/a/"* "$out/"
echo "Verified local assets in $out"
