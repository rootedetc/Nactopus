#!/bin/sh
# Nactopus IPC daemon.
# Polls $RUN/req (written by QML XMLHttpRequest PUT as stdOVIPuser:stdOVIP)
# and atomically publishes $RUN/state.json (mode 0644).
# Compatible with POSIX /bin/sh (BusyBox 1.21.1) and jq >= 1.5 (no --rawfile).
set -f
umask 077

ROOT=${NACTOPUS_ROOT:-/opt/nactopus}
RUN=${NACTOPUS_RUN:-/tmp/nactopus}
PKG=${NACTOPUS_PKG:-$ROOT/daemon/nactopus-pkg.sh}

load_conf() {
    _conf=$ROOT/etc/nactopus.conf
    [ -r "$_conf" ] || return 0
    _cr=$(printf '\r')
    while IFS='=' read -r _k _v || [ -n "$_k" ]; do
        _k=${_k%"$_cr"}
        _v=${_v%"$_cr"}
        case $_k in
            ''|'#'*) continue ;;
        esac
        case $_v in
            \"*\") _v=${_v#\"}; _v=${_v%\"} ;;
            \'*\') _v=${_v#\'}; _v=${_v%\'} ;;
        esac
        case $_k in
            NACTOPUS_INDEX_URL) [ -z "${NACTOPUS_INDEX_URL+x}" ] && NACTOPUS_INDEX_URL=$_v ;;
            NACTOPUS_WAVE) [ -z "${NACTOPUS_WAVE+x}" ] && NACTOPUS_WAVE=$_v ;;
            NACTOPUS_HARDWARE) [ -z "${NACTOPUS_HARDWARE+x}" ] && NACTOPUS_HARDWARE=$_v ;;
            NACTOPUS_HOOK_TIMEOUT) [ -z "${NACTOPUS_HOOK_TIMEOUT+x}" ] && NACTOPUS_HOOK_TIMEOUT=$_v ;;
            NACTOPUS_MAX_DOWNLOAD_BYTES) [ -z "${NACTOPUS_MAX_DOWNLOAD_BYTES+x}" ] && NACTOPUS_MAX_DOWNLOAD_BYTES=$_v ;;
            NACTOPUS_MAX_ARCHIVE_BYTES) [ -z "${NACTOPUS_MAX_ARCHIVE_BYTES+x}" ] && NACTOPUS_MAX_ARCHIVE_BYTES=$_v ;;
            NACTOPUS_FIRMWARE) [ -z "${NACTOPUS_FIRMWARE+x}" ] && NACTOPUS_FIRMWARE=$_v ;;
        esac
    done < "$_conf"
}
load_conf

JQ=${NACTOPUS_JQ:-$ROOT/bin/jq}
[ -x "$JQ" ] || JQ=$(command -v jq 2>/dev/null)
[ -n "$JQ" ] || { echo 'jq is required.' >&2; exit 1; }

for path in "$RUN" "$RUN/req" "$RUN/broken"; do
    [ ! -L "$path" ] || exit 1
done
mkdir -p "$RUN" && chmod 755 "$RUN" || exit 1

lock=$RUN/worker.lock
token=$RUN/worker.lock.tmp.$$
release_lock() {
    rm -f "$token"
    if [ "$(cat "$lock/pid" 2>/dev/null)" = "$$" ]; then
        rm -rf "$lock"
    fi
}
trap release_lock EXIT
trap 'exit 1' HUP INT TERM
printf '%s\n' "$$" > "$token" || exit 1
[ ! -L "$lock" ] || exit 1
if ! mkdir "$lock" 2>/dev/null; then
    # Link creation is exclusive even if the original worker is still starting.
    if [ -f "$lock/pid" ]; then
        old=$(cat "$lock/pid") || exit 1
        case $old in ''|*[!0-9]*) echo 'Invalid worker PID.' >&2; exit 1;; esac
        kill -0 "$old" 2>/dev/null && { echo "Worker lock held by live PID $old." >&2; exit 1; }
        mkdir "$lock/reclaim" 2>/dev/null || exit 1
        if [ "$(cat "$lock/pid")" != "$old" ]; then
            rmdir "$lock/reclaim"
            exit 1
        fi
        mv -f "$token" "$lock/pid" || exit 1
        rmdir "$lock/reclaim"
    fi
fi
if [ -f "$token" ]; then
    ln "$token" "$lock/pid" || exit 1
    rm -f "$token"
fi

ensure_file_writable() {
    [ ! -L "$1" ] || return 1
    [ -f "$1" ] || { [ ! -e "$1" ] && touch "$1"; } || return 1
    if id stdOVIPuser >/dev/null 2>&1; then
        chown stdOVIPuser:stdOVIP "$1" && chmod 660 "$1"
    else
        chmod 666 "$1"
    fi
}

ensure_req_file() {
    [ ! -L "$RUN/req" ] && : > "$RUN/req" || exit 1
}

publish_state() {
    _busy_flag=$1
    _busy_pkg=$2
    _status=$3
    _rid=$4
    _ract=$5
    _rok=$6
    _rerr=$7
    _snap=$RUN/worker.lock/snap.json
    if ! sh "$PKG" snapshot > "$_snap" 2>/dev/null ||
        ! "$JQ" -se 'length == 1 and (.[0] | type == "object")' "$_snap" >/dev/null 2>&1; then
        [ ! -f "$RUN/state.json" ] || { rm -f "$_snap"; return 1; }
        printf '{"online":false,"daemon_alive":true,"nactopus_version":"0.1.0","repo_url":"","device":{"wave":"unknown","firmware":"unknown","hardware":[]},"rescue":{"available":false,"backup_available":false,"boot_count":0,"overlay_disabled":false,"tweaks_disabled":false,"last_backup":"Never","partition_ok":true},"sources":[],"catalog":[],"installed":[]}\n' > "$_snap"
    fi
    "$JQ" \
        --argjson now "$(date +%s)" \
        --argjson busy_flag "$_busy_flag" \
        --arg busy "$_busy_pkg" \
        --arg status "$_status" \
        --arg rid "$_rid" \
        --arg ract "$_ract" \
        --argjson rok "$_rok" \
        --arg rerr "$_rerr" \
        '. + {
            heartbeat_ts: $now,
            busy: $busy_flag,
            busy_pkg: $busy,
            last_status: $status,
            last_request: { id: $rid, action: $ract, ok: $rok, error: $rerr }
        }' "$_snap" > "$RUN/state.json.new" \
        && chmod 644 "$RUN/state.json.new" \
        && mv -f "$RUN/state.json.new" "$RUN/state.json"
    rm -f "$_snap"
}

ensure_file_writable "$RUN/req" && ensure_file_writable "$RUN/broken" || exit 1

boot_msg=$(sh "$PKG" boot-init 2>&1 >/dev/null)
boot_rc=$?
last_id=''
last_handled_id=''
last_action=''
last_ok=true
last_err=''
last_status='Ready.'
if [ "$boot_rc" != 0 ] || [ -n "$boot_msg" ]; then
    last_status=${boot_msg:-Boot initialization failed.}
    last_ok=false
    last_err=$last_status
fi
publish_state false '' "$last_status" "$last_id" "$last_action" "$last_ok" "$last_err"

bad_req_ticks=0
idle_ticks=0

while :; do
    [ ! -L "$RUN/req" ] && [ ! -L "$RUN/broken" ] || exit 1
    if [ -s "$RUN/req" ]; then
        idle_ticks=0
        request=$lock/request
        dd if="$RUN/req" of="$request" bs=1 count=16385 2>/dev/null || exit 1
        _size=$(wc -c < "$request" | tr -d ' ')
        if [ "$_size" -gt 16384 ] 2>/dev/null; then
            bad_req_ticks=0
            ensure_req_file
            last_ok=false
            last_err='Request too large.'
            last_status='Request too large.'
            publish_state false '' "$last_status" '' '' false "$last_err"
            sleep 1
            continue
        fi

        if ! "$JQ" -se 'length == 1 and (.[0] | type == "object")' "$request" >/dev/null 2>&1; then
            # Wait 1 tick in case XMLHttpRequest PUT is still flushing.
            if [ "$bad_req_ticks" = 0 ]; then
                bad_req_ticks=1
                sleep 1
                continue
            fi
            bad_req_ticks=0
            ensure_req_file
            last_ok=false
            last_err='Malformed JSON request.'
            last_status='Malformed JSON request.'
            publish_state false '' "$last_status" '' '' false "$last_err"
            sleep 1
            continue
        fi

        bad_req_ticks=0
        ensure_req_file

        id=$("$JQ" -r 'if (.id | type) == "string" then .id else "" end' "$request" 2>/dev/null)

        if [ -n "$id" ] && [ "$id" = "$last_handled_id" ]; then
            publish_state false '' "$last_status" "$last_id" "$last_action" "$last_ok" "$last_err"
            rm -f "$request"
            sleep 1
            continue
        fi

        action=$("$JQ" -r '(.action // .command) | if type == "string" then . else "" end' "$request" 2>/dev/null)
        pkg=$("$JQ" -r 'if (.package | type) == "string" then .package else "" end' "$request" 2>/dev/null)
        source_id=$("$JQ" -r '.source_id | if type == "string" then . else "" end' "$request")
        url=$("$JQ" -r '.url | if type == "string" and (test("[\\n\\x00]")|not) then . else "" end' "$request")
        name=$("$JQ" -r '.name | if type == "string" then . else "" end' "$request")
        key=$("$JQ" -r 'if (.key | type) == "string" then .key else "" end' "$request" 2>/dev/null)
        has_values=$("$JQ" -r 'if (.values | type) == "object" then "true" else "false" end' "$request" 2>/dev/null)
        values_json=$("$JQ" -c 'if (.values | type) == "object" then .values else {} end' "$request" 2>/dev/null)
        value_json=$("$JQ" -c 'if has("value") then .value else null end' "$request" 2>/dev/null)

        result=$RUN/worker.lock/result
        err=$RUN/worker.lock/error
        : > "$result"
        : > "$err"

        # Publish busy state before executing action
        publish_state true "$pkg" "Running ${action}..." "$id" "$action" true ''

        case $action in
            sync|status)
                sh "$PKG" "$action" >"$result" 2>"$err"
                code=$? ;;
            install)
                if [ -n "$source_id" ]; then
                    sh "$PKG" install "$pkg" "$source_id"
                else
                    sh "$PKG" install "$pkg"
                fi >"$result" 2>"$err"
                code=$? ;;
            source_add)
                if [ -n "$name" ]; then
                    sh "$PKG" source-add "$url" "$name"
                else
                    sh "$PKG" source-add "$url"
                fi >"$result" 2>"$err"
                code=$? ;;
            source_remove|source_enable|source_disable)
                sh "$PKG" "source-${action#source_}" "$source_id" >"$result" 2>"$err"
                code=$? ;;
            update|uninstall|enable|disable|apply|get-config)
                sh "$PKG" "$action" "$pkg" >"$result" 2>"$err"
                code=$? ;;
            set_config|set-config)
                if [ "$has_values" = true ]; then
                    sh "$PKG" set-config-json "$pkg" "$values_json" >"$result" 2>"$err"
                    code=$?
                elif [ -n "$key" ]; then
                    sh "$PKG" set-config "$pkg" "$key" "$value_json" >"$result" 2>"$err"
                    code=$?
                else
                    echo 'Missing values object or key.' > "$err"
                    code=1
                fi ;;
            create_backup|backup)
                sh "$PKG" backup >"$result" 2>"$err"
                code=$? ;;
            *)
                echo 'Unknown or malformed request.' > "$err"
                code=1 ;;
        esac

        err_text=$(cat "$err" 2>/dev/null || :)
        if [ "$code" = 0 ]; then
            last_ok=true
            last_err=''
            last_status='Ready.'
        else
            last_ok=false
            last_err=$err_text
            last_status=${err_text:-Action failed.}
        fi
        last_id=$id
        [ -n "$id" ] && last_handled_id=$id
        last_action=$action

        publish_state false '' "$last_status" "$last_id" "$last_action" "$last_ok" "$last_err"
        rm -f "$request" "$result" "$err"
    else
        idle_ticks=$((idle_ticks + 1))
        bad_req_ticks=0
        if [ "$idle_ticks" -ge 5 ]; then
            idle_ticks=0
            publish_state false '' "$last_status" "$last_id" "$last_action" "$last_ok" "$last_err"
        fi
    fi
    sleep 1
done
