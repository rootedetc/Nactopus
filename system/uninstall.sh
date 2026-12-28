#!/bin/sh
set -eu
reboot_after=1
case ${1:-} in --no-reboot) reboot_after=0; shift;; '') ;; *) echo "Usage: $0 [--no-reboot]" >&2; exit 2;; esac
[ "$#" -eq 0 ] || exit 2
[ "$(id -u)" = 0 ] || { echo 'Run as root' >&2; exit 1; }
DEST=/opt/nactopus
systemctl stop nactopusd.service || :
# Do not remove the files if an overlay cannot be safely unmounted.
if [ -x "$DEST/system/overlay.sh" ]; then "$DEST/system/overlay.sh" stop; fi
systemctl stop nactopus-overlay.service nactopus-rescue.service || :
for u in nactopus-overlay nactopusd nactopus-rescue; do
    systemctl disable "$u.service" >/dev/null 2>&1 || :
    rm -f "/etc/systemd/system/$u.service"
done
systemctl daemon-reload
rm -rf "$DEST" /tmp/nactopus /run/nactopus
sync
printf '%s\n' 'Nactopus removed.'
[ "$reboot_after" -eq 0 ] || reboot
