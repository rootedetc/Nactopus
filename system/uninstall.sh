#!/bin/sh
set -eu
ROOT=${NACTOPUS_ROOT:-}
PROC=${NACTOPUS_PROC:-/proc}
SYSTEMCTL=${NACTOPUS_SYSTEMCTL:-systemctl}
root_ro() {
    [ -z "$ROOT" ] || return 1
    awk '$2=="/" {o=$4} END {exit o !~ /(^|,)ro(,|$)/}' "$PROC/mounts" 2>/dev/null
}
reboot_after=1
case ${1:-} in --no-reboot) reboot_after=0; shift;; '') ;; *) echo "Usage: $0 [--no-reboot]" >&2; exit 2;; esac
[ "$#" -eq 0 ] || exit 2
if ! { [ -n "$ROOT" ] && [ "${NACTOPUS_TEST_MODE:-0}" = 1 ]; }; then
    [ "$(id -u)" = 0 ] || { echo 'Run as root' >&2; exit 1; }
fi
DEST=$ROOT/opt/nactopus
UNITS=$ROOT/etc/systemd/system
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
trap restore_root 0
trap 'exit 1' HUP INT TERM
for u in $SERVICES; do
    "$SYSTEMCTL" stop "$u.service" || echo "Could not stop $u" >&2
done
if [ -f "$DEST/system/overlay.sh" ]; then
    sh "$DEST/system/overlay.sh" stop || exit 1
elif [ -s "$ROOT/run/nactopus/mounts" ]; then
    echo 'Cannot remove active overlay without overlay.sh' >&2
    exit 1
fi
if [ -f "$DEST/daemon/nactopus-pkg.sh" ]; then
    # Disable dependents first. Keep the installation intact on any failure.
    set --
    for pkg in "$DEST"/packages/*; do
        [ -d "$pkg" ] && [ ! -L "$pkg" ] && [ ! -e "$pkg/DISABLED" ] || continue
        set -- "$@" "$pkg/manifest.json"
    done
    if [ "$#" -gt 0 ]; then
        order=$("$DEST/bin/jq" -rs '
            def drain:
                if length == 0 then empty else
                    [.[].depends[]?.id] as $needed |
                    map(select(.id as $id | $needed | index($id) == null)) as $ready |
                    if ($ready|length) == 0 then error("dependency cycle")
                    else $ready[].id, ((. - $ready) | drain) end
                end;
            if all(.[]; .id | test("^[A-Za-z0-9_-]+$")) then drain
            else error("invalid package ID") end
        ' "$@") || exit 1
        for id in $order; do
            NACTOPUS_ROOT="$DEST" NACTOPUS_RUN="$ROOT/tmp/nactopus" \
                sh "$DEST/daemon/nactopus-pkg.sh" disable "$id" || {
                echo "Could not disable $id; uninstall stopped." >&2
                exit 1
            }
        done
    fi
fi
writable remove_units
"$SYSTEMCTL" daemon-reload
printf '%s\n' 'Removing /opt/nactopus, including installed packages, configuration, sources, and state.' >&2
rm -rf "$DEST" "$ROOT/tmp/nactopus" "$ROOT/run/nactopus"
sync
printf '%s\n' 'Nactopus removed.'
[ "$reboot_after" -eq 0 ] || reboot
