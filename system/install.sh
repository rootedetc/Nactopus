#!/bin/sh
set -eu
usage() { echo "Usage: $0 [--no-reboot]" >&2; exit 2; }
reboot_after=1
case ${1:-} in --no-reboot) reboot_after=0; shift;; '') ;; *) usage;; esac
[ "$#" -eq 0 ] || usage
[ "$(id -u)" = 0 ] || { echo 'Run as root' >&2; exit 1; }
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PKG=$(dirname "$HERE")
DEST=/opt/nactopus
UNITS=/etc/systemd/system
UI=/mnt/mmc_ovip/media/datastore/ui/HMIApplications
# Do not infer firmware from a single QML page. The version source must be
# supplied by the device integration once its authoritative location is known.
VERSION_FILE=${NACTOPUS_FIRMWARE_FILE:-/etc/nactopus-firmware-version}
[ -f "$VERSION_FILE" ] && [ "$(cat "$VERSION_FILE")" = 44.07.33.32 ] || { echo "Firmware 44.07.33.32 not verified at $VERSION_FILE" >&2; exit 1; }
[ -s "$PKG/pages/pages.txt" ] && [ -f "$PKG/daemon/nactopusd.sh" ] && [ -f "$PKG/daemon/nactopus-pkg.sh" ] || { echo 'Package lacks generated pages or daemon scripts' >&2; exit 1; }
[ -f "$UI/Conn/Internet/qml/InternetHMILib/INTERNET_0006SkinLogic.qml" ] || { echo 'Applications page missing' >&2; exit 1; }
actual=$(md5sum < "$UI/Conn/Internet/qml/InternetHMILib/INTERNET_0006SkinLogic.qml" | cut -c1-32)
[ "$actual" = 0a06510926c00a3d4c36e57f58a03e47 ] || { echo 'Applications page is not the supported stock page' >&2; exit 1; }
[ ! -e "$DEST" ] || { echo 'Existing installation detected; uninstall first' >&2; exit 1; }
for u in nactopus-rescue nactopus-overlay nactopusd; do
    [ ! -e "$UNITS/$u.service" ] && [ ! -L "$UNITS/$u.service" ] || { echo "Unit already exists: $u" >&2; exit 1; }
done
mkdir -p "$DEST/system" "$DEST/state" "$DEST/pages" "$DEST/daemon" "$DEST/bin"
cleanup() {
    for u in nactopus-overlay nactopusd nactopus-rescue; do systemctl disable "$u.service" >/dev/null 2>&1 || :; rm -f "$UNITS/$u.service"; done
    systemctl daemon-reload >/dev/null 2>&1 || :
    rm -rf "$DEST"
}
trap 'cleanup' 0
trap 'exit 1' HUP INT TERM
cp "$HERE"/*.sh "$DEST/system/"
cp -R "$PKG/pages/." "$DEST/pages/"
cp "$PKG/daemon/nactopusd.sh" "$PKG/daemon/nactopus-pkg.sh" "$DEST/daemon/"
printf '%s\n' 44.07.33.32 > "$DEST/firmware"
chmod 755 "$DEST/system/"*.sh "$DEST/daemon/"*.sh
for u in nactopus-rescue nactopus-overlay nactopusd; do
    if ! cp "$HERE/systemd/$u.service" "$UNITS/$u.service"; then exit 1; fi
done
if ! systemctl daemon-reload || ! systemctl enable nactopus-rescue.service nactopus-overlay.service nactopusd.service; then exit 1; fi
trap - 0 HUP INT TERM
sync
printf '%s\n' 'Nactopus installed. Confirm HMI readiness integration before rebooting.'
if [ "$reboot_after" -eq 1 ]; then reboot; fi
