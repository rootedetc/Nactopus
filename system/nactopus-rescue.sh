#!/bin/sh
# One invocation of start per kernel boot; confirmation never re-enables features.
set -eu
ROOT=${NACTOPUS_ROOT:-}
PROC=${NACTOPUS_PROC:-/proc}
S=$ROOT/opt/nactopus/state
RUN=$ROOT/run/nactopus
UP=$ROOT/tmp/uifwk.internalapp.runup_complete
PAGES=$ROOT/opt/nactopus/pages/pages.txt
NAC=$ROOT/var/lib/systemd/system_status.txt
HMI_RECOVER='RECOVER: (wayland|ovip-sys-hmi-uifwkmasterprocess|ovip-sys-hmi-uifwkappprocess|ovip-sys-conn-internet-app)'
GOOD=${NACTOPUS_GOOD_SECONDS:-60}
STABLE=${NACTOPUS_STABLE_SECONDS:-20}
WATCH_SLEEP=${NACTOPUS_WATCH_SLEEP:-5}
mkdir -p "$S" "$RUN"
put() { printf '%s\n' "$2" > "$1.new"; sync; mv -f "$1.new" "$1"; sync; }
uptime_s() {
    up=0
    [ -r "$PROC/uptime" ] || return 0
    read -r up rest < "$PROC/uptime" || up=0
    up=${up%%.*}
    case $up in ''|*[!0-9]*) up=0 ;; esac
}
recovers() {
    if [ ! -e "$NAC" ]; then
        echo 0
        return 0
    fi
    [ -r "$NAC" ] || return 0
    c=$(grep -cE "$HMI_RECOVER" "$NAC" 2>/dev/null) || [ "$?" = 1 ] || return 0
    case $c in ''|*[!0-9]*) return 0 ;; esac
    echo "$c"
}
boot_reason() {
    sed -n 's/.*run_rsn=\([0-9]*\).*/\1/p' "$PROC/cmdline" 2>/dev/null || :
}
running() {
    [ -e "$UP" ] || { since=; return 1; }
    now=
    for p in $programs; do
        pids=$(pidof "$p" 2>/dev/null || :)
        set -- $pids
        [ -n "${1:-}" ] || { since=; return 1; }
        now="$now $1"
    done
    if [ "$now" = "${same:-}" ] && [ -n "${since:-}" ]; then
        :
    else
        same=$now
        since=$up
    fi
    [ $((up - since)) -ge "$STABLE" ]
}
confirm_boot() {
    [ -e "$RUN/boot-counted" ] || { echo 'No counted boot to confirm' >&2; exit 1; }
    put "$S/boot-count" 0
}
case ${1:-} in
 start)
    [ ! -e "$RUN/boot-counted" ] || exit 0
    boot_id=
    if [ -r "$PROC/sys/kernel/random/boot_id" ]; then
        boot_id=$(cat "$PROC/sys/kernel/random/boot_id" 2>/dev/null || :)
    elif [ -r /proc/sys/kernel/random/boot_id ]; then
        boot_id=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || :)
    fi
    [ -n "$boot_id" ] || boot_id=$(date +%s-$$)
    put "$RUN/boot-id" "$boot_id"
    n=0
    if [ -e "$S/boot-count" ]; then
        n=$(cat "$S/boot-count")
        case $n in ''|*[!0-9]*|??????*) echo 'Invalid boot counter; refusing to start' >&2; exit 1 ;; esac
    fi
    cur_rec=$(recovers)
    rsn=$(boot_reason)
    if [ -e "$S/clean-shutdown" ]; then
        prev_rec=
        if [ -f "$S/last-recovers" ]; then
            prev_rec=$(cat "$S/last-recovers" 2>/dev/null || :)
            case $prev_rec in ''|*[!0-9]*) prev_rec= ;; esac
        fi
        case $rsn in
            10|11|12|13) ;;
            *)
                if [ -n "$prev_rec" ] && [ -n "$cur_rec" ] && [ "$cur_rec" -le "$prev_rec" ]; then
                    if [ "$n" -gt 0 ]; then n=$((n - 1)); fi
                fi
                ;;
        esac
    fi
    rm -f "$S/clean-shutdown"
    put "$S/last-recovers" "$cur_rec"
    # boot-count includes this boot; the preceding unconfirmed boots are n.
    if [ "$n" -ge 2 ]; then put "$S/overlay-disabled" rescue; fi
    if [ "$n" -ge 3 ]; then put "$S/tweaks-disabled" rescue; fi
    put "$S/boot-count" "$((n + 1))"
    : > "$RUN/boot-counted"
    ;;
 confirm)
    confirm_boot
    ;;
 watch)
    [ -e "$RUN/boot-counted" ] || exit 0
    trap 'put "$S/clean-shutdown" clean; exit 0' TERM INT
    programs=
    if [ -f "$PAGES" ]; then
        programs=$(awk '{print $5}' "$PAGES" 2>/dev/null || :)
    fi
    programs="UIFwkMasterProcess ${programs:-InternetApplication}"
    since=
    same=
    while :; do
        uptime_s
        if [ "$up" -ge "$GOOD" ] && running; then
            confirm_boot
            exit 0
        fi
        sleep "$WATCH_SLEEP" &
        wait $! || :
    done
    ;;
 status)
    n=0
    if [ -e "$S/boot-count" ]; then n=$(cat "$S/boot-count"); fi
    od=no; [ ! -e "$S/overlay-disabled" ] || od=yes
    td=no; [ ! -e "$S/tweaks-disabled" ] || td=yes
    bc=no; [ ! -e "$RUN/boot-counted" ] || bc=yes
    cs=no; [ ! -e "$S/clean-shutdown" ] || cs=yes
    printf 'boot-count: %s\noverlay-disabled: %s\ntweaks-disabled: %s\nboot-counted: %s\nclean-shutdown: %s\n' "$n" "$od" "$td" "$bc" "$cs"
    ;;
 reset)
    put "$S/boot-count" 0
    rm -f "$S/overlay-disabled" "$S/tweaks-disabled" "$S/clean-shutdown" "$S/last-recovers" "$S/guard-crashes"
    sync
    ;;
 *) echo "Usage: $0 start|confirm|watch|status|reset" >&2; exit 2 ;;
esac
