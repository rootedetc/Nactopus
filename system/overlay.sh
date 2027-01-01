#!/bin/sh
# Manifest: stock-md5 changed-md5 relative-stock-path relative-page-path [program unit].
set -eu
# Locate an executable on PATH without the command builtin (missing in BusyBox 1.21.1 ash).
# Handles empty PATH segments as "." and preserves caller's IFS and globbing state.
find_cmd() {
    case "$1" in
        */*)
            [ -f "$1" ] && [ -x "$1" ] || return 1
            printf '%s\n' "$1"
            return 0
            ;;
    esac
    _fc_old_ifs=${IFS-}
    _fc_ifs_set=${IFS+x}
    _fc_noglob=0
    case $- in *f*) _fc_noglob=1 ;; esac
    _fc_path=${PATH-}
    if [ -z "$_fc_path" ]; then
        _fc_path=.
    else
        case $_fc_path in *:) _fc_path="${_fc_path}." ;; esac
    fi
    IFS=:
    set -f
    for _fc_dir in $_fc_path; do
        [ -n "$_fc_dir" ] || _fc_dir=.
        if [ -f "$_fc_dir/$1" ] && [ -x "$_fc_dir/$1" ]; then
            if [ "$_fc_ifs_set" = x ]; then
                IFS=$_fc_old_ifs
            else
                unset IFS
            fi
            if [ "$_fc_noglob" -eq 0 ]; then set +f; fi
            printf '%s\n' "$_fc_dir/$1"
            return 0
        fi
    done
    if [ "$_fc_ifs_set" = x ]; then
        IFS=$_fc_old_ifs
    else
        unset IFS
    fi
    if [ "$_fc_noglob" -eq 0 ]; then set +f; fi
    return 1
}

has_cmd() {
    find_cmd "$1" >/dev/null 2>&1
}

ROOT=${NACTOPUS_ROOT:-}
BASE=$ROOT/opt/nactopus
UI=$ROOT/mnt/mmc_ovip/media/datastore/ui/HMIApplications
if [ ! -d "$UI" ] && [ -d "$ROOT/media/datastore/ui/HMIApplications" ]; then
    UI=$ROOT/media/datastore/ui/HMIApplications
fi
MANIFEST=$BASE/pages/pages.txt
RUN=$ROOT/run/nactopus
PROC=${NACTOPUS_PROC:-/proc}
S=$BASE/state
BROKEN=$ROOT/tmp/nactopus/broken
NAC=$ROOT/var/lib/systemd/system_status.txt
GUARD_SLEEP=${NACTOPUS_GUARD_SLEEP:-2}
safe_marker() {
    [ ! -L "$ROOT/tmp/nactopus" ] && [ ! -L "$BROKEN" ]
}
put() {
    printf '%s\n' "$2" > "$1.new"
    sync
    mv -f "$1.new" "$1"
    sync
}
recovers() {
    grep -cE 'RECOVER: (wayland|ovip-sys-hmi-uifwkmasterprocess|ovip-sys-hmi-uifwkappprocess|ovip-sys-conn-internet-app)' "$NAC" 2>/dev/null || :
}
trip() {
    result=0
    "$0" stop || result=1
    if [ "$1" = broken ]; then
        put "$S/overlay-disabled" guard:broken
    else
        crashes=$(cat "$S/guard-crashes" 2>/dev/null || :)
        case $crashes in '') crashes=0 ;; *[!0-9]*|0?*|??????*) crashes=1 ;; esac
        crashes=$((crashes + 1))
        put "$S/guard-crashes" "$crashes"
        if [ "$crashes" -ge 2 ]; then put "$S/overlay-disabled" guard:crash; fi
    fi
    exit "$result"
}
sum() { md5sum < "$1" | cut -c1-32; }
safe_path() { case $1 in ''|/*|..|../*|*/..|*/../*|*//* ) return 1;; esac; }
valid_hash() { case $1 in *[!0-9a-f]*|'') return 1;; esac; [ "${#1}" -eq 32 ]; }
wait_for_folders() {
    # Wait up to 10s for /opt/nactopus manifest and HMIApplications directory.
    i=0
    if has_cmd usleep; then
        while [ "$i" -lt 20 ] && { [ ! -e "$MANIFEST" ] || [ ! -d "$UI" ]; }; do
            i=$((i + 1))
            usleep 500000
        done
    else
        while [ "$i" -lt 10 ] && { [ ! -e "$MANIFEST" ] || [ ! -d "$UI" ]; }; do
            i=$((i + 1))
            sleep 1
        done
    fi
}
case ${1:-} in
 start)
    [ ! -e "$BASE/state/overlay-disabled" ] || exit 0
    [ -e "$RUN/boot-counted" ] || { echo 'Rescue did not count this boot' >&2; exit 1; }
    safe_marker || exit 1
    mkdir -p "$ROOT/tmp/nactopus"
    chmod 755 "$ROOT/tmp/nactopus"
    [ -e "$ROOT/tmp/nactopus/broken" ] || : > "$ROOT/tmp/nactopus/broken"
    chown stdOVIPuser:stdOVIP "$ROOT/tmp/nactopus/broken" 2>/dev/null || chmod 666 "$ROOT/tmp/nactopus/broken"
    wait_for_folders
    [ -s "$MANIFEST" ] || { echo 'Missing generated page manifest' >&2; exit 1; }
    mkdir -p "$RUN"
    [ ! -s "$RUN/mounts" ] || { echo 'Overlay already mounted or needs cleanup' >&2; exit 1; }
    count=0
    while read -r stock changed place page program unit extra; do
        [ -n "${stock:-}" ] || continue
        [ -z "${extra:-}" ] && valid_hash "$stock" && valid_hash "$changed" && safe_path "$place" && safe_path "$page" || exit 1
        [ -f "$UI/$place" ] && [ -f "$BASE/pages/$page" ] || exit 1
        [ "$(sum "$UI/$place")" = "$stock" ] && [ "$(sum "$BASE/pages/$page")" = "$changed" ] || { echo 'Page checksum mismatch' >&2; exit 1; }
        count=$((count + 1))
    done < "$MANIFEST"
    [ "$count" -gt 0 ] || exit 1
    : > "$RUN/mounts"
    while read -r stock changed place page program unit extra; do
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
    awk '{a[NR]=$0} END {for(i=NR;i>=1;i--) print a[i]}' "$RUN/mounts" > "$RUN/mounts.rev" || { rm -f "$RUN/mounts.rev"; exit 1; }
    while IFS= read -r place; do
        [ -n "$place" ] || continue
        safe_path "$place" || { failed=1; continue; }
        # Only unmount a mountpoint that still contains our verified page.
        changed=$(awk -v p="$place" '$3 == p {print $2; exit}' "$MANIFEST")
        if [ -n "$changed" ] && [ -f "$UI/$place" ] && [ "$(sum "$UI/$place")" = "$changed" ]; then
            umount "$UI/$place" || failed=1
        elif ! awk -v p="$UI/$place" '$2 == p {exit 1}' "$PROC/mounts"; then
            echo "Cannot verify removal of $place" >&2
            failed=1
        fi
    done < "$RUN/mounts.rev"
    rm -f "$RUN/mounts.rev"
    [ "$failed" -eq 0 ] || exit 1
    rm -f "$RUN/mounts"
    ;;
 guard)
    [ -s "$RUN/mounts" ] || exit 0
    trap 'exit 0' TERM INT
    safe_marker || exit 1
    [ ! -s "$BROKEN" ] || trip broken
    programs=$(awk 'NF {p=($5 ? $5 : "InternetApplication"); if (!seen[p]++) print p}' "$MANIFEST")
    set -f
    previous=
    baseline=$(recovers)
    while [ -s "$RUN/mounts" ]; do
        safe_marker || exit 1
        [ ! -s "$BROKEN" ] || trip broken
        current=
        for program in ${programs:-InternetApplication}; do
            pids=$(pidof "$program" 2>/dev/null || :)
            pid=${pids%% *}
            case " $previous " in
                *" $program=$pid "*) ;;
                *" $program="*)
                    # A missing process is enough to uncover. A fast restart
                    # between polls also counts with a critical recovery.
                    [ -n "$pid" ] || trip crash
                    count=$(recovers)
                    if [ "${count:-0}" -gt "${baseline:-0}" ]; then trip crash; fi
                    ;;
            esac
            [ -z "$pid" ] || current="$current $program=$pid"
        done
        previous=$current
        sleep "$GUARD_SLEEP" &
        wait $! || :
    done
    ;;
 *) echo "Usage: $0 start|stop|guard" >&2; exit 2 ;;
esac
