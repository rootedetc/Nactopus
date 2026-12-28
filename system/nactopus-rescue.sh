#!/bin/sh
# One invocation of start per kernel boot; confirmation never re-enables features.
set -eu
ROOT=${NACTOPUS_ROOT:-}
S=$ROOT/opt/nactopus/state
RUN=$ROOT/run/nactopus
mkdir -p "$S" "$RUN"
put() { printf '%s\n' "$2" > "$1.new"; sync; mv -f "$1.new" "$1"; sync; }
case ${1:-} in
 start)
    [ ! -e "$RUN/boot-counted" ] || exit 0
    n=0
    if [ -e "$S/boot-count" ]; then
        n=$(cat "$S/boot-count")
        case $n in ''|*[!0-9]*|??????*) echo 'Invalid boot counter; refusing to start' >&2; exit 1 ;; esac
    fi
    # boot-count includes this boot; the preceding unconfirmed boots are n.
    if [ "$n" -ge 2 ]; then put "$S/overlay-disabled" rescue; fi
    if [ "$n" -ge 3 ]; then put "$S/tweaks-disabled" rescue; fi
    put "$S/boot-count" "$((n + 1))"
    : > "$RUN/boot-counted"
    ;;
 confirm)
    [ -e "$RUN/boot-counted" ] || { echo 'No counted boot to confirm' >&2; exit 1; }
    put "$S/boot-count" 0
    ;;
 *) echo "Usage: $0 start|confirm" >&2; exit 2 ;;
esac
