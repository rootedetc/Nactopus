#!/bin/sh
# Nactopus non-blocking IPC daemon.
# Polls $RUN/req (written by QML XMLHttpRequest PUT as stdOVIPuser:stdOVIP)
# and atomically publishes $RUN/state.json (mode 0644).
# All volatile state (queue, progress, caches, staging, media, markers) lives in RAM ($RUN).
# Compatible with POSIX /bin/sh (BusyBox 1.21.1) and jq >= 1.5 (no --rawfile).
set -f
umask 077

SELF_SCRIPT=$0
case $SELF_SCRIPT in
    /*) ;;
    *)
        _self_dir=$(CDPATH= cd -- "$(dirname -- "$SELF_SCRIPT")" && pwd)
        SELF_SCRIPT="$_self_dir/${SELF_SCRIPT##*/}"
        ;;
esac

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
            NACTOPUS_SELF_UPDATE_URL) [ -z "${NACTOPUS_SELF_UPDATE_URL+x}" ] && NACTOPUS_SELF_UPDATE_URL=$_v ;;
            NACTOPUS_BOOT_UPDATE_CHECK) [ -z "${NACTOPUS_BOOT_UPDATE_CHECK+x}" ] && NACTOPUS_BOOT_UPDATE_CHECK=$_v ;;
            NACTOPUS_BOOT_CHECK_DELAY) [ -z "${NACTOPUS_BOOT_CHECK_DELAY+x}" ] && NACTOPUS_BOOT_CHECK_DELAY=$_v ;;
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

read_version() {
    if [ -n "${NACTOPUS_VERSION:-}" ]; then
        printf '%s' "$NACTOPUS_VERSION"
    elif [ -r "$ROOT/VERSION" ]; then
        IFS= read -r _ver < "$ROOT/VERSION" || :
        _cr=$(printf '\r')
        _ver=${_ver%"$_cr"}
        printf '%s' "${_ver:-0.2.0}"
    else
        printf '%s' '0.2.0'
    fi
}

BOOT_UPDATE_CHECK=${NACTOPUS_BOOT_UPDATE_CHECK:-1}
BOOT_CHECK_DELAY=${NACTOPUS_BOOT_CHECK_DELAY:-30}
case $BOOT_CHECK_DELAY in
    ''|*[!0-9]*) BOOT_CHECK_DELAY=30 ;;
esac

JQ=${NACTOPUS_JQ:-$ROOT/bin/jq}
[ -x "$JQ" ] || JQ=$(command -v jq 2>/dev/null)
[ -n "$JQ" ] || { echo 'jq is required.' >&2; exit 1; }

for path in "$RUN" "$RUN/req" "$RUN/broken" "$RUN/queue.json" "$RUN/progress.json" "$RUN/img"; do
    [ ! -L "$path" ] || exit 1
done
mkdir -p "$RUN" "$RUN/img" && chmod 755 "$RUN" "$RUN/img" || exit 1

lock=$RUN/worker.lock
media_lock=$RUN/media.lock
token=$RUN/worker.lock.tmp.$$
QUEUE_FILE=$RUN/queue.json
PROGRESS_FILE=$RUN/progress.json
RECENT_IDS_FILE=$RUN/recent-ids
BOOT_CHECKED_MARKER=$RUN/boot-update-checked
PROMPT_DISMISSED_MARKER=$RUN/update-prompt-dismissed

worker_pid=''
worker_id=''
worker_action=''
worker_pkg=''
worker_source_id=''
worker_is_boot_check=false
media_pid=''
boot_check_attempts=0

list_children() {
    while read -r _child _parent; do
        [ "$_parent" = "$1" ] || continue
        printf '%s\n' "$_child"
        (list_children "$_child")
    done < "$RUN/kill-ps.$$"
}

collect_pid_ppid() {
    ps -A -o pid,ppid > "$1" 2>/dev/null && return 0
    ps -o pid,ppid > "$1" 2>/dev/null && return 0
    # BusyBox ps may lack -o. The command name can contain spaces and ')'.
    for _stat in /proc/[0-9]*/stat; do
        IFS= read -r _line 2>/dev/null < "$_stat" || continue
        _spid=${_line%% *}
        _tail=${_line##*) }
        _tail=${_tail#* }
        _sppid=${_tail%% *}
        case $_spid in ''|*[!0-9]*) continue ;; esac
        case $_sppid in ''|*[!0-9]*) continue ;; esac
        printf '%s %s\n' "$_spid" "$_sppid"
    done > "$1"
}

kill_tree() {
    _kt_pid=$1
    [ -n "$_kt_pid" ] && kill -0 "$_kt_pid" 2>/dev/null || return 0
    collect_pid_ppid "$RUN/kill-ps.$$"
    _kt_kids=$(list_children "$_kt_pid")
    rm -f "$RUN/kill-ps.$$"
    for _kt_c in $_kt_kids; do kill -TERM "$_kt_c" 2>/dev/null || :; done
    kill -TERM "$_kt_pid" 2>/dev/null || :
    sleep 1
    for _kt_c in $_kt_kids; do kill -KILL "$_kt_c" 2>/dev/null || :; done
    kill -KILL "$_kt_pid" 2>/dev/null || :
    wait "$_kt_pid" 2>/dev/null || :
}

release_media_lock() {
    if [ "$(cat "$media_lock/pid" 2>/dev/null)" = "$$" ]; then
        rm -rf "$media_lock"
    fi
}

release_lock() {
    rm -f "$token"
    if [ "$(cat "$lock/pid" 2>/dev/null)" = "$$" ]; then
        rm -rf "$lock"
    fi
}

cleanup_all() {
    if [ -n "$worker_pid" ]; then
        kill_tree "$worker_pid"
    fi
    if [ -n "$media_pid" ]; then
        kill_tree "$media_pid"
    fi
    rm -f "$lock/media-pending" "$RUN/kill-ps.$$"
    release_media_lock
    rm -f "$PROGRESS_FILE" "$PROGRESS_FILE.$$"
    release_lock
}

trap cleanup_all EXIT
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

# Clean any stale media lock from a dead daemon PID
if [ -d "$media_lock" ] && [ ! -L "$media_lock" ]; then
    old_m=$(cat "$media_lock/pid" 2>/dev/null || :)
    case $old_m in
        ''|*[!0-9]*) rm -rf "$media_lock" ;;
        *) kill -0 "$old_m" 2>/dev/null || rm -rf "$media_lock" ;;
    esac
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

valid_id() {
    case $1 in
        [a-z]*) ;;
        *) return 1 ;;
    esac
    case $1 in
        *[!a-z0-9_]*) return 1 ;;
    esac
    [ "${#1}" -le 64 ]
}

ensure_queue_file() {
    if [ ! -r "$QUEUE_FILE" ] || ! "$JQ" -se 'length == 1 and (.[0] | type == "array")' "$QUEUE_FILE" >/dev/null 2>&1; then
        printf '[]\n' > "$QUEUE_FILE.$$" && chmod 644 "$QUEUE_FILE.$$" && mv -f "$QUEUE_FILE.$$" "$QUEUE_FILE"
    fi
}

queue_len() {
    ensure_queue_file
    "$JQ" -r 'length' "$QUEUE_FILE" 2>/dev/null || printf '0'
}

queue_append_unique() {
    _qa_id=$1 _qa_act=$2 _qa_pkg=$3 _qa_sid=$4
    ensure_queue_file
    # Skip if active worker is already running identical action+package
    if [ -n "$worker_pid" ] && [ "$worker_action" = "$_qa_act" ] && [ "$worker_pkg" = "$_qa_pkg" ]; then
        return 0
    fi
    "$JQ" -c \
        --arg id "$_qa_id" \
        --arg action "$_qa_act" \
        --arg pkg "$_qa_pkg" \
        --arg sid "$_qa_sid" \
        'if any(.[]; .action == $action and .package == $pkg)
         then .
         else . + [{id:$id, action:$action, package:$pkg, source_id:$sid, status:"queued"}]
         end' "$QUEUE_FILE" > "$QUEUE_FILE.$$" &&
        chmod 644 "$QUEUE_FILE.$$" &&
        mv -f "$QUEUE_FILE.$$" "$QUEUE_FILE"
}

queue_cancel() {
    _qc_job=$1 _qc_pkg=$2
    ensure_queue_file
    if [ -n "$_qc_job" ]; then
        "$JQ" -c --arg job "$_qc_job" 'map(select(.id != $job))' "$QUEUE_FILE" > "$QUEUE_FILE.$$"
    elif [ -n "$_qc_pkg" ]; then
        "$JQ" -c --arg pkg "$_qc_pkg" 'map(select(.package != $pkg))' "$QUEUE_FILE" > "$QUEUE_FILE.$$"
    else
        printf '[]\n' > "$QUEUE_FILE.$$"
    fi
    chmod 644 "$QUEUE_FILE.$$" && mv -f "$QUEUE_FILE.$$" "$QUEUE_FILE"
}

is_recent_id() {
    [ -n "$1" ] || return 1
    [ "$1" = "$last_handled_id" ] && return 0
    [ -f "$RECENT_IDS_FILE" ] || return 1
    grep -Fx -- "$1" "$RECENT_IDS_FILE" >/dev/null 2>&1
}

record_recent_id() {
    [ -n "$1" ] || return 0
    last_handled_id=$1
    printf '%s\n' "$1" >> "$RECENT_IDS_FILE"
    tail -n 64 "$RECENT_IDS_FILE" > "$RECENT_IDS_FILE.$$" 2>/dev/null &&
        mv -f "$RECENT_IDS_FILE.$$" "$RECENT_IDS_FILE" 2>/dev/null ||
        rm -f "$RECENT_IDS_FILE.$$"
}

publish_state() {
    _status=$1
    _rid=$2
    _ract=$3
    _rok=$4
    _rerr=$5
    _snap=$lock/snap.json
    ensure_queue_file
    _ver=$(read_version)
    if ! sh "$PKG" snapshot > "$_snap" 2>/dev/null ||
        ! "$JQ" -se 'length == 1 and (.[0] | type == "object")' "$_snap" >/dev/null 2>&1; then
        [ ! -f "$RUN/state.json" ] || { rm -f "$_snap"; return 1; }
        "$JQ" -cn --arg ver "$_ver" '{
            online:false,daemon_alive:true,nactopus_version:$ver,nand_minimal:true,
            repo_url:"",device:{wave:"unknown",firmware:"unknown",hardware:[]},
            rescue:{available:false,backup_available:false,boot_count:0,overlay_disabled:false,tweaks_disabled:false,last_backup:"Disabled (minimal NAND)",partition_ok:true},
            last_ack_id:"",active_job:null,queue:[],
            self_update:{current_version:$ver,available:false,version:"",changelog:"",requires_reboot:false,checked:false,applied_version:"",error:""},
            update_prompt:{pending:false,dismissed:false,checked_this_boot:false,self_update:{available:false,version:"",changelog:""},package_updates:[],total_count:0},
            media_cache:{},sources:[],catalog:[],installed:[]
        }' > "$_snap"
    fi

    _busy_flag=false
    _busy_pkg=''
    _active_job='null'
    if [ -n "$worker_pid" ] && kill -0 "$worker_pid" 2>/dev/null; then
        _busy_flag=true
        _busy_pkg=$worker_pkg
        if [ -r "$PROGRESS_FILE" ] && "$JQ" -se 'length == 1 and (.[0] | type == "object")' "$PROGRESS_FILE" >/dev/null 2>&1; then
            _active_job=$(cat "$PROGRESS_FILE")
        else
            _active_job=$("$JQ" -cn \
                --arg id "$worker_id" \
                --arg action "$worker_action" \
                --arg pkg "$worker_pkg" \
                --arg sid "$worker_source_id" \
                --arg detail "Running ${worker_action}..." \
                '{id:$id,action:$action,package:$pkg,source_id:$sid,phase:"running",percent:5,detail:$detail}')
        fi
    elif [ -n "$worker_pid" ]; then
        # Worker exited; keep busy=true until reap_worker finishes reading rc/err
        _busy_flag=true
        _busy_pkg=$worker_pkg
        if [ -r "$PROGRESS_FILE" ] && "$JQ" -se 'length == 1 and (.[0] | type == "object")' "$PROGRESS_FILE" >/dev/null 2>&1; then
            _active_job=$(cat "$PROGRESS_FILE")
        fi
    fi

    _queue_json=$(cat "$QUEUE_FILE" 2>/dev/null || printf '[]')
    "$JQ" \
        --argjson now "$(date +%s)" \
        --argjson busy_flag "$_busy_flag" \
        --arg busy "$_busy_pkg" \
        --arg status "$_status" \
        --arg ack "$last_ack_id" \
        --arg rid "$_rid" \
        --arg ract "$_ract" \
        --argjson rok "$_rok" \
        --arg rerr "$_rerr" \
        --argjson active_job "$_active_job" \
        --argjson queue "$_queue_json" \
        '. + {
            heartbeat_ts: $now,
            nand_minimal: true,
            busy: $busy_flag,
            busy_pkg: $busy,
            last_ack_id: $ack,
            active_job: $active_job,
            queue: $queue,
            last_status: $status,
            last_request: { id: $rid, action: $ract, ok: $rok, error: $rerr }
        }' "$_snap" > "$RUN/state.json.new" \
        && chmod 644 "$RUN/state.json.new" \
        && mv -f "$RUN/state.json.new" "$RUN/state.json"
    rm -f "$_snap"
}

start_worker() {
    _sw_id=$1 _sw_action=$2 _sw_pkg=$3 _sw_sid=$4 _sw_is_boot=$5
    shift 5
    worker_id=$_sw_id
    worker_action=$_sw_action
    worker_pkg=$_sw_pkg
    worker_source_id=$_sw_sid
    worker_is_boot_check=$_sw_is_boot

    w_result=$lock/worker.result
    w_err=$lock/worker.error
    w_rc=$lock/worker.rc
    rm -f "$w_result" "$w_err" "$w_rc" "$PROGRESS_FILE"
    : > "$w_result"
    : > "$w_err"

    if [ "$worker_is_boot_check" = false ]; then
        "$JQ" -cn \
            --arg id "$worker_id" \
            --arg action "$worker_action" \
            --arg pkg "$worker_pkg" \
            --arg sid "$worker_source_id" \
            --arg detail "Starting ${worker_action}..." \
            '{id:$id,action:$action,package:$pkg,source_id:$sid,phase:"starting",percent:5,detail:$detail}' \
            > "$PROGRESS_FILE.$$" 2>/dev/null &&
            chmod 644 "$PROGRESS_FILE.$$" 2>/dev/null &&
            mv -f "$PROGRESS_FILE.$$" "$PROGRESS_FILE" 2>/dev/null || rm -f "$PROGRESS_FILE.$$"
    fi

    (
        if [ "$worker_is_boot_check" = false ]; then
            export NACTOPUS_JOB_ID="$worker_id"
            export NACTOPUS_JOB_ACTION="$worker_action"
            export NACTOPUS_JOB_PACKAGE="$worker_pkg"
            export NACTOPUS_JOB_SOURCE_ID="$worker_source_id"
        fi
        sh "$PKG" "$@" >"$w_result" 2>"$w_err"
        printf '%s\n' "$?" > "$w_rc"
    ) &
    worker_pid=$!

    if [ "$worker_is_boot_check" = false ]; then
        last_id=$worker_id
        last_action=$worker_action
        last_ok=true
        last_err=''
        last_status="Running ${worker_action}..."
        publish_state "$last_status" "$last_id" "$last_action" "$last_ok" "$last_err"
    fi
}

start_media_worker() {
    _sm_u1=${1:-}
    _sm_u2=${2:-}
    _sm_u3=${3:-}
    _sm_u4=${4:-}
    [ -n "$_sm_u1" ] || return 1
    rm -rf "$media_lock"
    mkdir "$media_lock" 2>/dev/null || return 1
    printf '%s\n' "$$" > "$media_lock/pid"
    (
        set -- fetch-media "$_sm_u1"
        [ -n "$_sm_u2" ] && set -- "$@" "$_sm_u2"
        [ -n "$_sm_u3" ] && set -- "$@" "$_sm_u3"
        [ -n "$_sm_u4" ] && set -- "$@" "$_sm_u4"
        sh "$PKG" "$@" >"$media_lock/result" 2>"$media_lock/error"
        printf '%s\n' "$?" > "$media_lock/rc"
    ) &
    media_pid=$!
    return 0
}

reap_worker() {
    [ -n "$worker_pid" ] || return 0
    if kill -0 "$worker_pid" 2>/dev/null; then
        return 0
    fi
    wait "$worker_pid" 2>/dev/null || :
    _rc=$(cat "$lock/worker.rc" 2>/dev/null || printf '1')
    case $_rc in ''|*[!0-9]*) _rc=1 ;; esac
    _err_text=$(cat "$lock/worker.error" 2>/dev/null || :)
    _was_boot=$worker_is_boot_check
    _fin_id=$worker_id
    _fin_action=$worker_action

    rm -f "$lock/worker.result" "$lock/worker.error" "$lock/worker.rc" "$PROGRESS_FILE" "$PROGRESS_FILE.$$"
    worker_pid=''
    worker_id=''
    worker_action=''
    worker_pkg=''
    worker_source_id=''
    worker_is_boot_check=false

    _do_reexec=false
    if [ "$_was_boot" = true ]; then
        if [ "$_rc" = 0 ]; then
            last_boot_attempt_ts=0
            boot_check_attempts=0
        else
            last_boot_attempt_ts=$(date +%s)
        fi
    else
        last_id=$_fin_id
        last_action=$_fin_action
        if [ "$_rc" = 0 ]; then
            last_ok=true
            last_err=''
            last_status='Ready.'
            if [ "$_fin_action" = self_update ]; then
                _do_reexec=true
            fi
        else
            last_ok=false
            last_err=$_err_text
            last_status=${_err_text:-Action failed.}
        fi
    fi

    publish_state "$last_status" "$last_id" "$last_action" "$last_ok" "$last_err"

    if [ "$_do_reexec" = true ] && [ "${NACTOPUS_NO_REEXEC:-0}" != 1 ]; then
        if [ -n "$media_pid" ]; then
            kill_tree "$media_pid"
        fi
        rm -f "$lock/media-pending" "$RUN/kill-ps.$$"
        release_media_lock
        release_lock
        trap - EXIT HUP INT TERM
        if [ -r "$ROOT/daemon/nactopusd.sh" ]; then
            exec sh "$ROOT/daemon/nactopusd.sh"
        else
            exec sh "$SELF_SCRIPT"
        fi
    fi
    return 1
}

reap_media() {
    [ -n "$media_pid" ] || return 0
    if kill -0 "$media_pid" 2>/dev/null; then
        return 0
    fi
    wait "$media_pid" 2>/dev/null || :
    release_media_lock
    media_pid=''
    if [ -s "$lock/media-pending" ]; then
        _mp_u1=$(sed -n '1p' "$lock/media-pending")
        _mp_u2=$(sed -n '2p' "$lock/media-pending")
        _mp_u3=$(sed -n '3p' "$lock/media-pending")
        _mp_u4=$(sed -n '4p' "$lock/media-pending")
        rm -f "$lock/media-pending"
        start_media_worker "$_mp_u1" "$_mp_u2" "$_mp_u3" "$_mp_u4" || :
    fi
    publish_state "$last_status" "$last_id" "$last_action" "$last_ok" "$last_err"
    return 1
}

ensure_file_writable "$RUN/req" && ensure_file_writable "$RUN/broken" || exit 1
ensure_queue_file
rm -f "$PROGRESS_FILE" "$PROGRESS_FILE.$$"

boot_msg=$(sh "$PKG" boot-init 2>&1 >/dev/null)
boot_rc=$?
last_id=''
last_ack_id=''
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

daemon_start_ts=$(date +%s)
last_boot_attempt_ts=0
publish_state "$last_status" "$last_id" "$last_action" "$last_ok" "$last_err"

bad_req_ticks=0
idle_ticks=0

while :; do
    [ ! -L "$RUN/req" ] && [ ! -L "$RUN/broken" ] || exit 1
    _did_work=false

    # 1. Reap finished background workers promptly
    if [ -n "$worker_pid" ]; then
        if ! reap_worker; then
            _did_work=true
            idle_ticks=0
        fi
    fi
    if [ -n "$media_pid" ]; then
        if ! reap_media; then
            _did_work=true
            idle_ticks=0
        fi
    fi

    # 2. Check for incoming IPC request (always polled, even while worker is busy)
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
            publish_state "$last_status" '' '' false "$last_err"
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
            publish_state "$last_status" '' '' false "$last_err"
            sleep 1
            continue
        fi

        bad_req_ticks=0
        ensure_req_file

        id=$("$JQ" -r '.id | if type == "string" and (test("[\\r\\n\\x00]") | not) then . else "" end' "$request" 2>/dev/null)
        if is_recent_id "$id"; then
            last_ack_id=$id
            publish_state "$last_status" "$last_id" "$last_action" "$last_ok" "$last_err"
            rm -f "$request"
            continue
        fi

        action=$("$JQ" -r '(.action // .command) | if type == "string" and (test("[\\r\\n\\x00]") | not) then . else "" end' "$request" 2>/dev/null)
        pkg=$("$JQ" -r '.package | if type == "string" and (test("[\\r\\n\\x00]") | not) then . else "" end' "$request" 2>/dev/null)
        source_id=$("$JQ" -r '.source_id | if type == "string" and (test("[\\r\\n\\x00]") | not) then . else "" end' "$request" 2>/dev/null)
        url=$("$JQ" -r '.url | if type == "string" and (test("[\\r\\n\\x00]") | not) then . else "" end' "$request" 2>/dev/null)
        name=$("$JQ" -r '.name | if type == "string" and (test("[\\r\\n\\x00]") | not) then . else "" end' "$request" 2>/dev/null)
        key=$("$JQ" -r '.key | if type == "string" and (test("[\\r\\n\\x00]") | not) then . else "" end' "$request" 2>/dev/null)
        job_action=$("$JQ" -r '.job_action | if type == "string" and (test("[\\r\\n\\x00]") | not) then . else "" end' "$request" 2>/dev/null)
        job_id=$("$JQ" -r '.job_id | if type == "string" and (test("[\\r\\n\\x00]") | not) then . else "" end' "$request" 2>/dev/null)
        has_values=$("$JQ" -r 'if (.values | type) == "object" then "true" else "false" end' "$request" 2>/dev/null)
        values_json=$("$JQ" -c 'if (.values | type) == "object" then .values else {} end' "$request" 2>/dev/null)
        value_json=$("$JQ" -c 'if has("value") then .value else null end' "$request" 2>/dev/null)

        # Immediately ACK consumption of request
        [ -n "$id" ] && last_ack_id=$id
        [ -n "$id" ] && record_recent_id "$id"

        case $action in
            enqueue)
                _qok=true
                _qerr=''
                case $job_action in
                    install|update|uninstall)
                        if ! valid_id "$pkg"; then
                            _qok=false
                            _qerr='Invalid package ID for enqueue.'
                        elif [ -n "$source_id" ] && ! valid_id "$source_id"; then
                            _qok=false
                            _qerr='Invalid source ID for enqueue.'
                        else
                            queue_append_unique "${id:-job-$(date +%s)}" "$job_action" "$pkg" "$source_id" || {
                                _qok=false
                                _qerr='Failed to update queue.'
                            }
                        fi ;;
                    self_update)
                        queue_append_unique "${id:-job-$(date +%s)}" 'self_update' '' '' || {
                            _qok=false
                            _qerr='Failed to update queue.'
                        } ;;
                    *)
                        _qok=false
                        _qerr='Invalid job_action for enqueue.' ;;
                esac
                last_id=$id
                last_action=$action
                last_ok=$_qok
                last_err=$_qerr
                [ -z "$worker_pid" ] && last_status=${_qerr:-Ready.}
                publish_state "$last_status" "$last_id" "$last_action" "$last_ok" "$last_err"
                rm -f "$request"
                _did_work=true ;;

            update_all)
                _inc_self=$("$JQ" -r 'if has("include_self") then (if (.include_self | type) == "boolean" then (if .include_self then "true" else "false" end) else "invalid" end) else "true" end' "$request" 2>/dev/null)
                if [ "$_inc_self" = invalid ]; then
                    last_id=$id; last_action=$action; last_ok=false; last_err='Invalid include_self flag.'
                else
                    _snap_ua=$lock/update-all.snap
                    if [ -r "$RUN/state.json" ] && "$JQ" -se 'length == 1 and (.[0] | type == "object")' "$RUN/state.json" >/dev/null 2>&1; then
                        cp "$RUN/state.json" "$_snap_ua"
                    else
                        sh "$PKG" snapshot > "$_snap_ua" 2>/dev/null || printf '{}' > "$_snap_ua"
                    fi
                    _ua_list=$lock/update-all.list
                    "$JQ" -r '(.installed // [])[] | select(.update_available == true) | "\(.id)\t\(.source_id // "")"' "$_snap_ua" > "$_ua_list" 2>/dev/null || : > "$_ua_list"
                    _ua_base=${id:-ua-$(date +%s)}
                    while IFS='	' read -r _upkg _usid; do
                        [ -n "$_upkg" ] && valid_id "$_upkg" || continue
                        if [ -n "$_usid" ] && ! valid_id "$_usid"; then
                            _usid=''
                        fi
                        queue_append_unique "${_ua_base}:${_upkg}" 'update' "$_upkg" "$_usid" || :
                    done < "$_ua_list"
                    if [ "$_inc_self" = true ] && "$JQ" -e '(.self_update.available // false) == true' "$_snap_ua" >/dev/null 2>&1; then
                        queue_append_unique "${_ua_base}:self_update" 'self_update' '' '' || :
                    fi
                    rm -f "$_snap_ua" "$_ua_list"
                    : > "$PROMPT_DISMISSED_MARKER"
                    last_id=$id; last_action=$action; last_ok=true; last_err=''
                    [ -z "$worker_pid" ] && last_status='Updates queued.'
                fi
                publish_state "$last_status" "$last_id" "$last_action" "$last_ok" "$last_err"
                rm -f "$request"
                _did_work=true ;;

            queue_cancel)
                if queue_cancel "$job_id" "$pkg"; then
                    last_id=$id; last_action=$action; last_ok=true; last_err=''
                    [ -z "$worker_pid" ] && last_status='Queue updated.'
                else
                    last_id=$id; last_action=$action; last_ok=false; last_err='Failed to cancel queued job.'
                fi
                publish_state "$last_status" "$last_id" "$last_action" "$last_ok" "$last_err"
                rm -f "$request"
                _did_work=true ;;

            dismiss_update_prompt)
                : > "$PROMPT_DISMISSED_MARKER"
                last_id=$id; last_action=$action; last_ok=true; last_err=''
                [ -z "$worker_pid" ] && last_status='Ready.'
                publish_state "$last_status" "$last_id" "$last_action" "$last_ok" "$last_err"
                rm -f "$request"
                _did_work=true ;;

            fetch_media)
                if ! "$JQ" -e '
                    def valid_https: type == "string" and test("\\Ahttps://[^/?#]") and (test("[[:space:][:cntrl:]]") | not);
                    (.urls | type == "array") and ((.urls | length) >= 1) and ((.urls | length) <= 4) and (.urls | all(valid_https))
                ' "$request" >/dev/null 2>&1; then
                    last_id=$id; last_action=$action; last_ok=false; last_err='Invalid media URLs (1-4 HTTPS URLs required).'
                    publish_state "$last_status" "$last_id" "$last_action" "$last_ok" "$last_err"
                elif [ -n "$media_pid" ] && kill -0 "$media_pid" 2>/dev/null; then
                    # Coalesce latest validated request so background icon fetches never trigger error banners.
                    "$JQ" -r '.urls[]' "$request" > "$lock/media-pending" 2>/dev/null || :
                    last_id=$id; last_action=$action; last_ok=true; last_err=''
                    publish_state "$last_status" "$last_id" "$last_action" "$last_ok" "$last_err"
                else
                    _m_u1=$("$JQ" -r '.urls[0] // empty' "$request")
                    _m_u2=$("$JQ" -r '.urls[1] // empty' "$request")
                    _m_u3=$("$JQ" -r '.urls[2] // empty' "$request")
                    _m_u4=$("$JQ" -r '.urls[3] // empty' "$request")
                    if start_media_worker "$_m_u1" "$_m_u2" "$_m_u3" "$_m_u4"; then
                        last_id=$id; last_action=$action; last_ok=true; last_err=''
                    else
                        last_id=$id; last_action=$action; last_ok=false; last_err='Cannot acquire media lock.'
                    fi
                    publish_state "$last_status" "$last_id" "$last_action" "$last_ok" "$last_err"
                fi
                rm -f "$request"
                _did_work=true ;;

            clear_media)
                if sh "$PKG" clear-media >/dev/null 2>&1; then
                    last_id=$id; last_action=$action; last_ok=true; last_err=''
                    [ -z "$worker_pid" ] && last_status='Media cache cleared.'
                else
                    last_id=$id; last_action=$action; last_ok=false; last_err='Failed to clear media cache.'
                fi
                publish_state "$last_status" "$last_id" "$last_action" "$last_ok" "$last_err"
                rm -f "$request"
                _did_work=true ;;

            *)
                # Direct serialized worker actions (backward compatible)
                if [ -n "$worker_pid" ]; then
                    last_id=$id
                    last_action=$action
                    last_ok=false
                    last_err='Another operation is in progress.'
                    last_status='Another operation is in progress.'
                    publish_state "$last_status" "$last_id" "$last_action" "$last_ok" "$last_err"
                    rm -f "$request"
                    _did_work=true
                else
                    case $action in
                        sync|status)
                            start_worker "$id" "$action" '' '' false "$action" ;;
                        install)
                            if [ -n "$source_id" ]; then
                                start_worker "$id" "$action" "$pkg" "$source_id" false install "$pkg" "$source_id"
                            else
                                start_worker "$id" "$action" "$pkg" '' false install "$pkg"
                            fi ;;
                        source_add)
                            if [ -n "$name" ]; then
                                start_worker "$id" "$action" '' '' false source-add "$url" "$name"
                            else
                                start_worker "$id" "$action" '' '' false source-add "$url"
                            fi ;;
                        source_remove|source_enable|source_disable)
                            start_worker "$id" "$action" '' "$source_id" false "source-${action#source_}" "$source_id" ;;
                        update|uninstall|enable|disable|apply|get-config)
                            start_worker "$id" "$action" "$pkg" '' false "$action" "$pkg" ;;
                        set_config|set-config)
                            if [ "$has_values" = true ]; then
                                start_worker "$id" "$action" "$pkg" '' false set-config-json "$pkg" "$values_json"
                            elif [ -n "$key" ]; then
                                start_worker "$id" "$action" "$pkg" '' false set-config "$pkg" "$key" "$value_json"
                            else
                                last_id=$id; last_action=$action; last_ok=false
                                last_err='Missing values object or key.'
                                last_status=$last_err
                                publish_state "$last_status" "$last_id" "$last_action" "$last_ok" "$last_err"
                            fi ;;
                        self_update)
                            start_worker "$id" 'self_update' '' '' false self-update ;;
                        check_self_update)
                            start_worker "$id" 'check_self_update' '' '' false check-self-update ;;
                        boot_check_updates)
                            start_worker "$id" 'boot_check_updates' '' '' false boot-check-updates ;;
                        create_backup|backup)
                            start_worker "$id" "$action" '' '' false backup ;;
                        *)
                            last_id=$id; last_action=$action; last_ok=false
                            last_err='Unknown or malformed request.'
                            last_status=$last_err
                            publish_state "$last_status" "$last_id" "$last_action" "$last_ok" "$last_err" ;;
                    esac
                    rm -f "$request"
                    _did_work=true
                fi ;;
        esac
    fi

    # 3. Pop and dispatch next queued job if worker is idle
    if [ -z "$worker_pid" ]; then
        _qlen=$(queue_len)
        if [ "$_qlen" -gt 0 ] 2>/dev/null; then
            _head=$lock/queue-head.json
            "$JQ" -c '.[0]' "$QUEUE_FILE" > "$_head" 2>/dev/null
            "$JQ" -c '.[1:]' "$QUEUE_FILE" > "$QUEUE_FILE.$$" &&
                chmod 644 "$QUEUE_FILE.$$" &&
                mv -f "$QUEUE_FILE.$$" "$QUEUE_FILE"
            _q_id=$("$JQ" -r '.id // ""' "$_head" 2>/dev/null)
            _q_act=$("$JQ" -r '.action // ""' "$_head" 2>/dev/null)
            _q_pkg=$("$JQ" -r '.package // ""' "$_head" 2>/dev/null)
            _q_sid=$("$JQ" -r '.source_id // ""' "$_head" 2>/dev/null)
            rm -f "$_head"
            case $_q_act in
                install)
                    if [ -n "$_q_sid" ]; then
                        start_worker "$_q_id" 'install' "$_q_pkg" "$_q_sid" false install "$_q_pkg" "$_q_sid"
                    else
                        start_worker "$_q_id" 'install' "$_q_pkg" '' false install "$_q_pkg"
                    fi ;;
                update)
                    start_worker "$_q_id" 'update' "$_q_pkg" "$_q_sid" false update "$_q_pkg" ;;
                uninstall)
                    start_worker "$_q_id" 'uninstall' "$_q_pkg" '' false uninstall "$_q_pkg" ;;
                self_update)
                    start_worker "$_q_id" 'self_update' '' '' false self-update ;;
            esac
            _did_work=true
            idle_ticks=0
        fi
    fi

    # 4. Automatic once-per-boot update check (exponential backoff, max 5 offline retries per boot)
    if [ -z "$worker_pid" ] && [ "$BOOT_UPDATE_CHECK" = 1 ] && [ ! -e "$BOOT_CHECKED_MARKER" ] && [ "$boot_check_attempts" -lt 5 ]; then
        _now=$(date +%s)
        _elapsed=$((_now - daemon_start_ts))
        if [ "$_elapsed" -ge "$BOOT_CHECK_DELAY" ] 2>/dev/null; then
            case $boot_check_attempts in
                0) _bc_backoff=0 ;;
                1) _bc_backoff=30 ;;
                2) _bc_backoff=60 ;;
                3) _bc_backoff=120 ;;
                *) _bc_backoff=240 ;;
            esac
            if [ "$last_boot_attempt_ts" = 0 ] || [ "$((_now - last_boot_attempt_ts))" -ge "$_bc_backoff" ] 2>/dev/null; then
                last_boot_attempt_ts=$_now
                boot_check_attempts=$((boot_check_attempts + 1))
                start_worker "boot-check-$_now" 'boot_check_updates' '' '' true boot-check-updates
                _did_work=true
                idle_ticks=0
            fi
        fi
    fi

    # 5. Refresh live progress while worker active, or idle heartbeat every 5 ticks
    if [ "$_did_work" = false ]; then
        bad_req_ticks=0
        if [ -n "$worker_pid" ]; then
            publish_state "$last_status" "$last_id" "$last_action" "$last_ok" "$last_err"
            idle_ticks=0
        else
            idle_ticks=$((idle_ticks + 1))
            if [ "$idle_ticks" -ge 5 ]; then
                idle_ticks=0
                publish_state "$last_status" "$last_id" "$last_action" "$last_ok" "$last_err"
            fi
        fi
    fi

    sleep 1
done
