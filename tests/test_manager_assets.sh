#!/bin/sh
# Exercise the real check and refusal paths using a signed release directory.
set -eu
assets=$(cd "${1:?signed asset directory required}" && pwd)
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export NACTOPUS_ROOT="$tmp/root" NACTOPUS_RUN="$tmp/run" NACTOPUS_FIRMWARE=44.07.33.32
export NACTOPUS_SELF_UPDATE_URL=$(sed -n 's/^NACTOPUS_SELF_UPDATE_URL=//p' etc/nactopus.conf)
export FIXTURE="$tmp"
mkdir -p "$tmp/root/etc/keys" "$tmp/root/bin" "$tmp/run"
cp etc/keys/nactopus.pub "$tmp/root/etc/keys/"
cp "$assets/nactopus-release.json" "$assets/nactopus-release.json.sig" "$tmp/"
echo 0.0.0 > "$tmp/root/VERSION"
cat > "$tmp/root/bin/curl" <<'MOCK'
#!/bin/sh
while [ "$#" -gt 0 ] && [ "$1" != -o ]; do shift; done
case "$3" in
    https://github.com/rootedetc/Nactopus/releases/latest/download/nactopus-release.json|https://github.com/rootedetc/Nactopus/releases/latest/download/nactopus-release.json.sig)
        cp "$FIXTURE/${3##*/}" "$2" ;;
    *) touch "$FIXTURE/unexpected-download"; exit 1 ;;
esac
MOCK
chmod +x "$tmp/root/bin/curl"
manager() { sh daemon/nactopus-pkg.sh "$@"; }
manager check-self-update > "$tmp/result"
jq -e --arg version "$(cat VERSION)" '.checked and .version == $version and .requires_reinstall and .available == false' "$tmp/result" >/dev/null
if manager self-update >"$tmp/refusal" 2>&1; then exit 1; fi
grep -qi 'reinstall required' "$tmp/refusal"
test "$(cat "$tmp/root/VERSION")" = 0.0.0
test ! -e "$tmp/unexpected-download"
cp VERSION "$tmp/root/VERSION"
manager check-self-update > "$tmp/result"
jq -e '.checked and .version == .current_version and .available == false and .error == ""' "$tmp/result" >/dev/null
printf ' ' >> "$tmp/nactopus-release.json"
if manager check-self-update >"$tmp/result"; then exit 1; fi
jq -e '.error == "Self-update signature verification failed."' "$tmp/result" >/dev/null
echo 'Manager fixture passed'
