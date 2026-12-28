#!/bin/sh
# Manifest: stock-md5 changed-md5 relative-stock-path relative-page-path.
set -eu
ROOT=${NACTOPUS_ROOT:-}
BASE=$ROOT/opt/nactopus
UI=$ROOT/mnt/mmc_ovip/media/datastore/ui/HMIApplications
MANIFEST=$BASE/pages/pages.txt
RUN=$ROOT/run/nactopus
sum() { md5sum < "$1" | cut -c1-32; }
safe_path() { case $1 in ''|/*|..|../*|*/..|*/../*|*//* ) return 1;; esac; }
valid_hash() { case $1 in *[!0-9a-f]*|'') return 1;; esac; [ "${#1}" -eq 32 ]; }
case ${1:-} in
 start)
    [ ! -e "$BASE/state/overlay-disabled" ] || exit 0
    [ -e "$RUN/boot-counted" ] || { echo 'Rescue did not count this boot' >&2; exit 1; }
    [ -s "$MANIFEST" ] || { echo 'Missing generated page manifest' >&2; exit 1; }
    mkdir -p "$RUN"
    [ ! -s "$RUN/mounts" ] || { echo 'Overlay already mounted or needs cleanup' >&2; exit 1; }
    count=0
    while read -r stock changed place page extra; do
        [ -n "${stock:-}" ] || continue
        [ -z "${extra:-}" ] && valid_hash "$stock" && valid_hash "$changed" && safe_path "$place" && safe_path "$page" || exit 1
        [ -f "$UI/$place" ] && [ -f "$BASE/pages/$page" ] || exit 1
        [ "$(sum "$UI/$place")" = "$stock" ] && [ "$(sum "$BASE/pages/$page")" = "$changed" ] || { echo 'Page checksum mismatch' >&2; exit 1; }
        count=$((count + 1))
    done < "$MANIFEST"
    [ "$count" -gt 0 ] || exit 1
    : > "$RUN/mounts"
    while read -r stock changed place page extra; do
        [ -n "${stock:-}" ] || continue
        # Record before mounting so interruption cannot lose track of a mount.
        printf '%s\n' "$place" >> "$RUN/mounts"
        if ! mount -o bind "$BASE/pages/$page" "$UI/$place" || [ "$(sum "$UI/$place")" != "$changed" ]; then
            "$0" stop || :; exit 1
        fi
    done < "$MANIFEST"
    ;;
 stop)
    [ -f "$RUN/mounts" ] || exit 0
    failed=0
    while IFS= read -r place; do
        safe_path "$place" || { failed=1; continue; }
        # Only unmount a mountpoint that still contains our verified page.
        changed=$(awk -v p="$place" '$3 == p {print $2; exit}' "$MANIFEST")
        if [ -n "$changed" ] && [ -f "$UI/$place" ] && [ "$(sum "$UI/$place")" = "$changed" ]; then
            umount "$UI/$place" || failed=1
        fi
    done < "$RUN/mounts"
    [ "$failed" -eq 0 ] || exit 1
    rm -f "$RUN/mounts"
    ;;
 *) echo "Usage: $0 start|stop" >&2; exit 2 ;;
esac
