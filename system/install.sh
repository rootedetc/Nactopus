#!/bin/sh
set -eu
ROOT=${NACTOPUS_ROOT:-}
PROC=${NACTOPUS_PROC:-/proc}
SYSTEMCTL=${NACTOPUS_SYSTEMCTL:-systemctl}
usage() { echo "Usage: $0 [--no-reboot]" >&2; exit 2; }
reboot_after=1
case ${1:-} in --no-reboot) reboot_after=0; shift;; '') ;; *) usage;; esac
[ "$#" -eq 0 ] || usage
if ! { [ -n "$ROOT" ] && [ "${NACTOPUS_TEST_MODE:-0}" = 1 ]; }; then
    [ "$(id -u)" = 0 ] || { echo 'Run as root' >&2; exit 1; }
fi
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PKG=$(dirname "$HERE")
DEST=$ROOT/opt/nactopus
UNITS=$ROOT/etc/systemd/system
UI=$ROOT/mnt/mmc_ovip/media/datastore/ui/HMIApplications
# Do not infer firmware from a single QML page. Accept the version file, the
# system os-release BUILD_ID or an explicit environment override.
VERSION_FILE=${NACTOPUS_FIRMWARE_FILE:-$ROOT/etc/nactopus-firmware-version}
root_ro() {
    [ -z "$ROOT" ] || return 1
    awk '$2=="/" {o=$4} END {exit o !~ /(^|,)ro(,|$)/}' "$PROC/mounts" 2>/dev/null
}
SERVICES="nactopusd nactopus-guard nactopus-overlay nactopus-rescue-watch nactopus-rescue"
WANTS=$UNITS/oip-cpi-mandatory.target.wants
orig_ro=0
if [ -z "$ROOT" ] && root_ro; then orig_ro=1; fi
restore_root() {
    [ "$orig_ro" = 1 ] || return 0
    root_ro && return 0
    sync
    if ! mount -o remount,ro / || ! root_ro; then
        echo 'CRITICAL: could not restore read-only root filesystem' >&2
        return 1
    fi
}
writable() {
    if [ "$orig_ro" = 1 ] && root_ro; then
        mount -o remount,rw / || return 1
    fi
    if "$@"; then w_code=0; else w_code=$?; fi
    sync
    restore_root || return 1
    return "$w_code"
}
remove_units() {
    for u in $SERVICES; do
        for f in "$WANTS/$u.service" "$UNITS/$u.service"; do
            rm -f "$f" || return 1
            [ ! -e "$f" ] && [ ! -L "$f" ] || return 1
        done
    done
    return 0
}
install_units() {
    mkdir -p "$WANTS" || return 1
    for u in $SERVICES; do
        cp "$HERE/systemd/$u.service" "$UNITS/$u.service" || return 1
        ln -s "/etc/systemd/system/$u.service" "$WANTS/$u.service" || return 1
        [ -s "$UNITS/$u.service" ] && [ -L "$WANTS/$u.service" ] || return 1
    done
}
firmware_ok=0
if [ -f "$VERSION_FILE" ] && [ "$(cat "$VERSION_FILE" 2>/dev/null || :)" = 44.07.33.32 ]; then
    firmware_ok=1
fi
if [ "$firmware_ok" -eq 0 ] && [ -f "$ROOT/etc/os-release" ]; then
    build_id=$(sed -n 's/^BUILD_ID=//p' "$ROOT/etc/os-release" 2>/dev/null | head -n 1 | tr -d '\r') || build_id=
    case $build_id in
        \"*\") build_id=${build_id#\"}; build_id=${build_id%\"} ;;
        \'*\') build_id=${build_id#\'}; build_id=${build_id%\'} ;;
    esac
    case $build_id in
        44.07.33.32|44.07.33.32_*|44.07.33.32-*) firmware_ok=1 ;;
    esac
fi
if [ "${NACTOPUS_FIRMWARE:-}" = 44.07.33.32 ]; then
    firmware_ok=1
fi
[ "$firmware_ok" -eq 1 ] || { echo "Firmware 44.07.33.32 not verified at $VERSION_FILE or $ROOT/etc/os-release" >&2; exit 1; }
[ -s "$PKG/pages/pages.txt" ] || { echo 'Run tools/make_pages.py <stock-folder> <pages-folder> first' >&2; exit 1; }
[ -f "$PKG/ui/NactopusApp.qml" ] || { echo 'Package lacks ui/NactopusApp.qml' >&2; exit 1; }
[ -f "$PKG/daemon/nactopusd.sh" ] && [ -f "$PKG/daemon/nactopus-pkg.sh" ] || { echo 'Package lacks daemon scripts' >&2; exit 1; }
[ -f "$UI/Conn/Internet/qml/InternetHMILib/INTERNET_0006SkinLogic.qml" ] || { echo 'Applications page missing' >&2; exit 1; }
actual=$(md5sum < "$UI/Conn/Internet/qml/InternetHMILib/INTERNET_0006SkinLogic.qml" | cut -c1-32)
[ "$actual" = 0a06510926c00a3d4c36e57f58a03e47 ] || { echo 'Applications page is not the supported stock page' >&2; exit 1; }
[ ! -e "$DEST" ] && [ ! -L "$DEST" ] || { echo 'Existing installation detected; uninstall first' >&2; exit 1; }
for u in $SERVICES; do
    [ -s "$HERE/systemd/$u.service" ] || exit 1
    for f in "$UNITS/$u.service" "$WANTS/$u.service"; do
        [ ! -e "$f" ] && [ ! -L "$f" ] || { echo "Already exists: $f" >&2; exit 1; }
    done
done
units_started=0
cleanup() {
    trap '' HUP INT TERM
    if [ "$units_started" = 1 ]; then
        writable remove_units || echo 'Unit rollback failed' >&2
        restore_root || return 1
        "$SYSTEMCTL" daemon-reload || :
    fi
    rm -rf "$DEST"
}
trap cleanup 0
trap 'exit 1' HUP INT TERM
mkdir -p "$DEST/etc" "$DEST/cache/sources" "$DEST/config" "$DEST/packages" "$DEST/backups" \
    "$DEST/bin" "$DEST/ui" "$DEST/pages" "$DEST/daemon" "$DEST/system" "$DEST/state"
chmod 700 "$DEST/cache" "$DEST/config" "$DEST/backups" "$DEST/state"
if [ -f "$PKG/etc/sources.json" ] && [ ! -e "$DEST/etc/sources.json" ]; then
    cp "$PKG/etc/sources.json" "$DEST/etc/sources.json"
    chmod 644 "$DEST/etc/sources.json"
fi
if [ -f "$PKG/repo/index.json" ] && [ ! -e "$DEST/cache/sources/official.json" ]; then
    cp "$PKG/repo/index.json" "$DEST/cache/sources/official.json"
fi
cp "$HERE"/*.sh "$DEST/system/"
cp -R "$PKG/pages/." "$DEST/pages/"
cp -R "$PKG/ui/." "$DEST/ui/"
cp "$PKG/daemon/nactopusd.sh" "$PKG/daemon/nactopus-pkg.sh" "$DEST/daemon/"
if [ -f "$PKG/etc/nactopus.conf" ]; then
    cp "$PKG/etc/nactopus.conf" "$DEST/etc/nactopus.conf"
    chmod 644 "$DEST/etc/nactopus.conf"
fi
if [ -f "$PKG/etc/ca-bundle.crt" ]; then
    cp "$PKG/etc/ca-bundle.crt" "$DEST/etc/ca-bundle.crt"
    chmod 644 "$DEST/etc/ca-bundle.crt"
fi
for b in curl jq; do
    if [ -f "$PKG/bin/$b" ]; then
        cp "$PKG/bin/$b" "$DEST/bin/$b"
        chmod 755 "$DEST/bin/$b"
    fi
done
if [ -f "$PKG/repo/index.json" ] && [ ! -e "$DEST/cache/index.json" ]; then
    cp "$PKG/repo/index.json" "$DEST/cache/index.json"
    chmod 644 "$DEST/cache/index.json"
fi
printf '%s\n' 44.07.33.32 > "$DEST/firmware"
[ -e "$DEST/wave" ] || printf '%s\n' 'Wave 4' > "$DEST/wave"
chmod 755 "$DEST/system/"*.sh "$DEST/daemon/"*.sh
chmod 755 "$DEST" "$DEST/packages" "$DEST/ui" "$DEST/pages"
chmod -R a+rX "$DEST/ui" "$DEST/pages"
units_started=1
writable install_units
"$SYSTEMCTL" daemon-reload
trap - 0 HUP INT TERM
sync
printf '%s\n' 'Nactopus installed.'
if [ "$reboot_after" -eq 1 ]; then reboot; fi
