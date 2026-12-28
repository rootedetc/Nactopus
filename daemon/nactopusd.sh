#!/bin/sh
# One writer publishes req by rename; one worker claims and executes it.
set -f
umask 077
ROOT=${NACTOPUS_ROOT:-/opt/nactopus}
RUN=${NACTOPUS_RUN:-/tmp/nactopus}
PKG=${NACTOPUS_PKG:-$ROOT/daemon/nactopus-pkg.sh}
JQ=${NACTOPUS_JQ:-$ROOT/bin/jq}
[ -x "$JQ" ] || JQ=$(command -v jq 2>/dev/null)
[ -n "$JQ" ] || { echo 'jq is required.' >&2; exit 1; }
mkdir -p "$RUN" || exit 1
# An existing lock requires operator inspection after an unclean shutdown.
mkdir "$RUN/worker.lock" 2>/dev/null || { echo 'Worker lock exists.' >&2; exit 1; }
trap 'rm -rf "$RUN/worker.lock"; exit' HUP INT TERM
trap 'rm -rf "$RUN/worker.lock"' EXIT
while :; do
    if mv "$RUN/req" "$RUN/worker.lock/request" 2>/dev/null; then
        request=$RUN/worker.lock/request
        id=$("$JQ" -r 'if (.id | type) == "string" then .id else "" end' "$request" 2>/dev/null)
        command=$("$JQ" -r 'if (.command | type) == "string" then .command else "" end' "$request" 2>/dev/null)
        pkg=$("$JQ" -r 'if (.package | type) == "string" then .package else "" end' "$request" 2>/dev/null)
        key=$("$JQ" -r 'if (.key | type) == "string" then .key else "" end' "$request" 2>/dev/null)
        value=$("$JQ" -r 'if (.value | type) == "string" then .value else "" end' "$request" 2>/dev/null)
        result=$RUN/worker.lock/result; err=$RUN/worker.lock/error
        : > "$result"; : > "$err"
        case $command in
            sync|status) sh "$PKG" "$command" >"$result" 2>"$err"; code=$?;;
            install|uninstall|enable|disable|get-config|apply) sh "$PKG" "$command" "$pkg" >"$result" 2>"$err"; code=$?;;
            set-config) sh "$PKG" "$command" "$pkg" "$key" "$value" >"$result" 2>"$err"; code=$?;;
            *) echo 'Unknown or malformed request.' > "$err"; code=1;;
        esac
        ok=false; [ "$code" != 0 ] || ok=true
        "$JQ" -n --arg id "$id" --arg command "$command" --argjson ok "$ok" --rawfile error "$err" --rawfile output "$result" '{id:$id,command:$command,ok:$ok,error:$error,result:(try ($output | fromjson) catch null)}' > "$RUN/state.json.new" && mv -f "$RUN/state.json.new" "$RUN/state.json"
        rm -f "$request" "$result" "$err"
    fi
    sleep 1
done
