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
            NACTOPUS_DIRECTORY_URL) [ -z "${NACTOPUS_DIRECTORY_URL+x}" ] && NACTOPUS_DIRECTORY_URL=$_v ;;
            NACTOPUS_SELF_UPDATE_URL) [ -z "${NACTOPUS_SELF_UPDATE_URL+x}" ] && NACTOPUS_SELF_UPDATE_URL=$_v ;;
            NACTOPUS_BOOT_UPDATE_CHECK) [ -z "${NACTOPUS_BOOT_UPDATE_CHECK+x}" ] && NACTOPUS_BOOT_UPDATE_CHECK=$_v ;;
            NACTOPUS_BOOT_CHECK_DELAY) [ -z "${NACTOPUS_BOOT_CHECK_DELAY+x}" ] && NACTOPUS_BOOT_CHECK_DELAY=$_v ;;
            NACTOPUS_WAVE) [ -z "${NACTOPUS_WAVE+x}" ] && NACTOPUS_WAVE=$_v ;;
            NACTOPUS_HARDWARE) [ -z "${NACTOPUS_HARDWARE+x}" ] && NACTOPUS_HARDWARE=$_v ;;
            NACTOPUS_HOOK_TIMEOUT) [ -z "${NACTOPUS_HOOK_TIMEOUT+x}" ] && NACTOPUS_HOOK_TIMEOUT=$_v ;;
            NACTOPUS_MAX_DOWNLOAD_BYTES) [ -z "${NACTOPUS_MAX_DOWNLOAD_BYTES+x}" ] && NACTOPUS_MAX_DOWNLOAD_BYTES=$_v ;;
            NACTOPUS_MAX_ARCHIVE_BYTES) [ -z "${NACTOPUS_MAX_ARCHIVE_BYTES+x}" ] && NACTOPUS_MAX_ARCHIVE_BYTES=$_v ;;
            NACTOPUS_LAUNCH_MAX_BYTES) [ -z "${NACTOPUS_LAUNCH_MAX_BYTES+x}" ] && NACTOPUS_LAUNCH_MAX_BYTES=$_v ;;
            NACTOPUS_LAUNCH_MAX_MIRRORS) [ -z "${NACTOPUS_LAUNCH_MAX_MIRRORS+x}" ] && NACTOPUS_LAUNCH_MAX_MIRRORS=$_v ;;
            NACTOPUS_LAUNCH_MAX_LEASES) [ -z "${NACTOPUS_LAUNCH_MAX_LEASES+x}" ] && NACTOPUS_LAUNCH_MAX_LEASES=$_v ;;
            NACTOPUS_LAUNCH_LEASE_TTL) [ -z "${NACTOPUS_LAUNCH_LEASE_TTL+x}" ] && NACTOPUS_LAUNCH_LEASE_TTL=$_v ;;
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
        printf '%s' "${_ver:-0.0.0}"
    else
        printf '%s' '0.0.0'
    fi
}

BOOT_UPDATE_CHECK=${NACTOPUS_BOOT_UPDATE_CHECK:-1}
BOOT_CHECK_DELAY=${NACTOPUS_BOOT_CHECK_DELAY:-30}
case $BOOT_CHECK_DELAY in
    ''|*[!0-9]*) BOOT_CHECK_DELAY=30 ;;
esac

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

JQ=${NACTOPUS_JQ:-$ROOT/bin/jq}
[ -x "$JQ" ] || JQ=$(find_cmd jq 2>/dev/null)
[ -n "$JQ" ] || { echo 'jq is required.' >&2; exit 1; }

for path in "$RUN" "$RUN/req" "$RUN/broken" "$RUN/launch-req" "$RUN/queue.json" "$RUN/progress.json" "$RUN/prompt.json" "$RUN/prompt-response.json" "$RUN/img" "$RUN/launch" "$RUN/launch-leases" "$RUN/launch-results"; do
    [ ! -L "$path" ] || exit 1
done
mkdir -p "$RUN" "$RUN/img" "$RUN/launch" "$RUN/launch-leases" "$RUN/launch-results" &&
    chmod 755 "$RUN" "$RUN/img" "$RUN/launch" "$RUN/launch-leases" "$RUN/launch-results" || exit 1

lock=$RUN/worker.lock
media_lock=$RUN/media.lock
token=$RUN/worker.lock.tmp.$$
QUEUE_FILE=$RUN/queue.json
PROGRESS_FILE=$RUN/progress.json
PROMPT_FILE=$RUN/prompt.json
PROMPT_RESPONSE_FILE=$RUN/prompt-response.json
RECENT_IDS_FILE=$RUN/recent-ids
BOOT_CHECKED_MARKER=$RUN/boot-update-checked
PROMPT_DISMISSED_MARKER=$RUN/update-prompt-dismissed
LAST_RESULT_FILE=$lock/last_result.json
PEM_REQUEST_FILE=$lock/request.pem
PEM_PIN_MARKER=$lock/pem-pin-created
PEM_SHIM_FILE=$lock/pem-sources-shim.sh
SETTINGS_TOKEN_FILE=$lock/settings-token.json
SETTINGS_BACKUP_FILE=$lock/settings-prev.json
SETTINGS_BACKUP_META=$lock/settings-prev.meta
LAUNCH_REQUEST_FILE=$RUN/launch-req
LAUNCH_RESULT_ROOT=$RUN/launch-results

SOURCES_HELPER_PATH=''
if [ -r "$ROOT/daemon/sources.sh" ]; then
    SOURCES_HELPER_PATH=$ROOT/daemon/sources.sh
elif [ -r "$PKG" ]; then
    _pkg_dir=${PKG%/*}
    if [ "$_pkg_dir" != "$PKG" ] && [ -r "$_pkg_dir/sources.sh" ]; then
        SOURCES_HELPER_PATH=$_pkg_dir/sources.sh
    fi
fi

worker_pid=''
worker_id=''
worker_action=''
worker_pkg=''
worker_source_id=''
worker_start_ts=''
worker_is_boot_check=false
worker_mode='legacy'
worker_struct_action=''
worker_gate_op=''
worker_gate_pkg=''
worker_gate_sid=''
worker_ua_include_self=false
worker_ua_base=''
worker_pem_mode=''
worker_pem_url=''
worker_pem_token=''
worker_settings_pkg=''
worker_settings_has_values=false
worker_settings_values='{}'
worker_settings_key=''
worker_settings_value='null'
worker_settings_approve=false
worker_settings_token=''
media_pid=''
launch_pid=''
launch_token=''
launch_package=''
launch_release_requested=false
launch_bad_req_ticks=0
last_launch_prune_ts=$(date +%s)
boot_check_attempts=0

w_mode='legacy'
w_struct_action=''
w_gate_op=''
w_gate_pkg=''
w_gate_sid=''
w_ua_include_self=false
w_ua_base=''
w_pem_mode=''
w_pem_url=''
w_pem_token=''
w_settings_pkg=''
w_settings_has_values=false
w_settings_values='{}'
w_settings_key=''
w_settings_value='null'
w_settings_approve=false
w_settings_token=''

list_children() {
    while read -r _child _parent; do
        [ "$_parent" = "$1" ] || continue
        printf '%s\n' "$_child"
        (list_children "$_child")
    done < "$RUN/kill-ps.$$"
}

normalize_pid_ppid() {
    _npp_rows=0
    _npp_line=0
    while read -r _npp_pid _npp_ppid _npp_extra; do
        _npp_line=$((_npp_line + 1))
        [ -n "$_npp_pid$_npp_ppid$_npp_extra" ] || continue
        if [ "$_npp_line" -eq 1 ] && [ "$_npp_pid" = PID ] &&
            [ "$_npp_ppid" = PPID ] && [ -z "$_npp_extra" ]; then
            continue
        fi
        case $_npp_pid in ''|*[!0-9]*) return 1 ;; esac
        case $_npp_ppid in ''|*[!0-9]*) return 1 ;; esac
        [ -z "$_npp_extra" ] || return 1
        printf '%s %s\n' "$_npp_pid" "$_npp_ppid" || return 1
        _npp_rows=$((_npp_rows + 1))
    done < "$1" > "$2"
    [ "$_npp_rows" -gt 0 ]
}

collect_pid_ppid() {
    _cpp_raw=$1.raw
    _cpp_norm=$1.norm
    # Non-desktop BusyBox ps may ignore -o and exit 0 with its default columns.
    if ps -A -o pid,ppid > "$_cpp_raw" 2>/dev/null &&
        normalize_pid_ppid "$_cpp_raw" "$_cpp_norm" &&
        mv -f "$_cpp_norm" "$1" 2>/dev/null; then
        rm -f "$_cpp_raw"
        return 0
    fi
    if ps -o pid,ppid > "$_cpp_raw" 2>/dev/null &&
        normalize_pid_ppid "$_cpp_raw" "$_cpp_norm" &&
        mv -f "$_cpp_norm" "$1" 2>/dev/null; then
        rm -f "$_cpp_raw"
        return 0
    fi
    rm -f "$_cpp_raw" "$_cpp_norm"
    # The command name can contain spaces and ')'. Enable globbing only in
    # this subshell because nactopusd.sh deliberately runs with set -f.
    (
        set +f
        for _stat in "${NACTOPUS_PROC:-/proc}"/[0-9]*/stat; do
            IFS= read -r _line 2>/dev/null < "$_stat" || continue
            _spid=${_line%% *}
            _tail=${_line##*) }
            _tail=${_tail#* }
            _sppid=${_tail%% *}
            case $_spid in ''|*[!0-9]*) continue ;; esac
            case $_sppid in ''|*[!0-9]*) continue ;; esac
            printf '%s %s\n' "$_spid" "$_sppid"
        done
    ) > "$1"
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
    if [ -n "$launch_pid" ]; then
        kill_tree "$launch_pid"
    fi
    rm -f "$lock/media-pending" "$lock/launch-request" "$RUN/kill-ps.$$"
    if [ -f "$PEM_PIN_MARKER" ] && [ ! -L "$PEM_PIN_MARKER" ]; then
        _ca_pin=$(cat "$PEM_PIN_MARKER" 2>/dev/null || :)
        case $_ca_pin in
            "$ROOT/etc/keys/"*.pub)
                [ -f "$_ca_pin" ] && [ ! -L "$_ca_pin" ] && rm -f "$_ca_pin" || : ;;
        esac
        rm -f "$PEM_PIN_MARKER"
    fi
    if [ -f "$SETTINGS_BACKUP_META" ] && [ ! -L "$SETTINGS_BACKUP_META" ]; then
        _ca_cfg=$(sed -n '1p' "$SETTINGS_BACKUP_META" 2>/dev/null || :)
        _ca_prev=$(sed -n '2p' "$SETTINGS_BACKUP_META" 2>/dev/null || :)
        if [ -n "$_ca_cfg" ] && [ -n "$_ca_prev" ] && [ -f "$_ca_prev" ] && [ ! -L "$_ca_prev" ]; then
            cp -p "$_ca_prev" "$_ca_cfg.$$.tmp" 2>/dev/null && mv -f "$_ca_cfg.$$.tmp" "$_ca_cfg" 2>/dev/null || rm -f "$_ca_cfg.$$.tmp"
        fi
        rm -f "$SETTINGS_BACKUP_META" "$SETTINGS_BACKUP_FILE"
    fi
    rm -f "$PEM_REQUEST_FILE" "$PEM_REQUEST_FILE.$$" "$lock/pemder."* "$lock/pemder.check."* "$PROMPT_RESPONSE_FILE.$$"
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

cat > "$PEM_SHIM_FILE" <<'PEMSHIM'
#!/bin/sh
if [ -n "${NACTOPUS_REAL_SOURCES_HELPER:-}" ] && [ -r "$NACTOPUS_REAL_SOURCES_HELPER" ]; then
    . "$NACTOPUS_REAL_SOURCES_HELPER"
fi
if [ "${NACTOPUS_IPC_PEM_MODE:-}" = preview ] &&
    [ -n "${NACTOPUS_IPC_PEM_FILE:-}" ] && [ -r "$NACTOPUS_IPC_PEM_FILE" ]; then
    source_key_file() {
        _skf_id=$1
        if [ -r "$ROOT/etc/keys/$_skf_id.pub" ] && [ ! -L "$ROOT/etc/keys/$_skf_id.pub" ]; then
            printf '%s' "$ROOT/etc/keys/$_skf_id.pub"
            return 0
        fi
        if [ "$_skf_id" = official ] && [ -r "$ROOT/etc/publisher.pub" ] && [ ! -L "$ROOT/etc/publisher.pub" ]; then
            printf '%s' "$ROOT/etc/publisher.pub"
            return 0
        fi
        printf '%s' "$NACTOPUS_IPC_PEM_FILE"
        return 0
    }
fi
PEMSHIM
chmod 600 "$PEM_SHIM_FILE" 2>/dev/null || exit 1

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

valid_token() {
    [ -n "$1" ] || return 1
    [ "${#1}" -le 512 ] || return 1
    case $1 in
        *[!A-Za-z0-9._~+/=:@%-]*) return 1 ;;
    esac
}

valid_launch_token() {
    [ -n "$1" ] && [ "${#1}" -le 80 ] || return 1
    case $1 in *[!A-Za-z0-9-]*) return 1 ;; esac
}

valid_prompt_id() {
    [ -n "$1" ] && [ "${#1}" -le 64 ] || return 1
    case $1 in *[!A-Za-z0-9_-]*) return 1 ;; esac
}

read_active_prompt_json() {
    if [ ! -f "$PROMPT_FILE" ] || [ -L "$PROMPT_FILE" ] || [ ! -r "$PROMPT_FILE" ]; then
        printf 'null'
        return 0
    fi
    _rap_out=$("$JQ" -ce '
        if type != "object" then null
        else
            (.type) as $t |
            if ((.id | type) != "string") or ((.id | length) == 0) or ((.id | length) > 64) or ((.id | test("^[A-Za-z0-9_-]+$")) | not) then null
            elif ([ "confirm", "choose", "notice" ] | index($t)) == null then null
            elif ((.title | type) != "string") or ((.message | type) != "string") then null
            else {
                id: .id,
                type: $t,
                title: .title,
                message: .message,
                yesLabel: (if (.yesLabel | type) == "string" and (.yesLabel | length) > 0 then .yesLabel else "Yes" end),
                noLabel: (if (.noLabel | type) == "string" and (.noLabel | length) > 0 then .noLabel else "No" end),
                okLabel: (if (.okLabel | type) == "string" and (.okLabel | length) > 0 then .okLabel else "OK" end),
                options: (if (.options | type) == "array" then [.options[] | select(type == "string")] else [] end),
                default: (if (.default | type) == "string" then .default else "" end),
                timeout: (if (.timeout | type) == "number" and .timeout >= 1 and .timeout <= 300 then (.timeout | floor) else 60 end),
                created_at: (if (.created_at | type) == "number" and .created_at >= 0 then (.created_at | floor) else 0 end)
            }
            end
        end
    ' "$PROMPT_FILE" 2>/dev/null || printf 'null')
    [ -n "$_rap_out" ] || _rap_out='null'
    printf '%s' "$_rap_out"
}

enrich_active_job_json() {
    _eaj_raw=$1 _eaj_now=$2
    if [ -z "$_eaj_raw" ] || [ "$_eaj_raw" = null ]; then
        printf 'null'
        return 0
    fi
    _eaj_elapsed=0
    case $worker_start_ts in
        ''|*[!0-9]*) _eaj_elapsed=0 ;;
        *)
            _eaj_elapsed=$((_eaj_now - worker_start_ts))
            [ "$_eaj_elapsed" -ge 0 ] 2>/dev/null || _eaj_elapsed=0
            ;;
    esac
    printf '%s' "$_eaj_raw" | "$JQ" -c --argjson elapsed "$_eaj_elapsed" '
        if type == "object" then
            . + {
                step_index: (if (.step_index | type) == "number" and .step_index >= 0 then (.step_index | floor) else 0 end),
                step_total: (if (.step_total | type) == "number" and .step_total >= 0 then (.step_total | floor) else 0 end),
                elapsed_s: $elapsed
            }
        else null end
    ' 2>/dev/null || printf 'null'
}

valid_fingerprint() {
    [ "${#1}" -eq 64 ] || return 1
    case $1 in
        *[!0-9a-f]*) return 1 ;;
    esac
}

valid_operation() {
    case $1 in
        install|update|update_all|enable|disable|uninstall) return 0 ;;
    esac
    return 1
}

daemon_sha256_file() {
    if has_cmd sha256sum; then
        sha256sum "$1" 2>/dev/null | cut -d ' ' -f1
    elif has_cmd shasum; then
        shasum -a 256 "$1" 2>/dev/null | cut -d ' ' -f1
    elif has_cmd openssl; then
        openssl dgst -sha256 "$1" 2>/dev/null | sed 's/^.*= //'
    else
        return 1
    fi
}

daemon_sha256_str() {
    _dss_tmp=$lock/sha-str.${2:-tmp}.$$
    printf '%s' "$1" > "$_dss_tmp" 2>/dev/null || { rm -f "$_dss_tmp"; return 1; }
    _dss_out=$(daemon_sha256_file "$_dss_tmp") || { rm -f "$_dss_tmp"; return 1; }
    rm -f "$_dss_tmp"
    printf '%s' "$_dss_out" | tr 'A-F' 'a-f'
}

daemon_boot_id() {
    _dbi_path=''
    [ "$ROOT" != /opt/nactopus ] || _dbi_path=/run/nactopus/boot-id
    for _dbi_file in "${NACTOPUS_BOOT_ID_FILE:-}" "$_dbi_path" "$ROOT/run/nactopus/boot-id" "$RUN/boot-id" /proc/sys/kernel/random/boot_id; do
        [ -n "$_dbi_file" ] && [ -r "$_dbi_file" ] || continue
        _dbi_val=$(tr -d '[:space:]' < "$_dbi_file" 2>/dev/null || :)
        if [ -n "$_dbi_val" ]; then
            printf '%s' "$_dbi_val"
            return 0
        fi
    done
    printf '%s' "${NACTOPUS_BOOT_ID:-}" | tr -d '[:space:]'
}

random_opaque_token() {
    if has_cmd openssl; then
        _rot=$(openssl rand -hex 32 2>/dev/null || :)
        _rot=$(printf '%s' "$_rot" | tr 'A-F' 'a-f')
        if valid_fingerprint "$_rot"; then
            printf '%s' "$_rot"
            return 0
        fi
    fi
    _rot=$(daemon_sha256_str "$(date +%s)-$$-${RANDOM:-0}-$RUN-${1:-token}" tok) || return 1
    printf '%s' "$_rot"
}

pem_fingerprint_file() {
    _pff_pem=$1 _pff_tag=${2:-fp}
    _pff_open=$(find_cmd openssl 2>/dev/null) || return 2
    [ -n "$_pff_open" ] || return 2
    _pff_der=$lock/pemder.$_pff_tag.$$
    rm -f "$_pff_der"
    if ! "$_pff_open" pkey -pubin -in "$_pff_pem" -outform DER -out "$_pff_der" 2>/dev/null; then
        rm -f "$_pff_der"
        return 1
    fi
    _pff_fp=$(daemon_sha256_file "$_pff_der") || { rm -f "$_pff_der"; return 2; }
    rm -f "$_pff_der"
    _pff_fp=$(printf '%s' "$_pff_fp" | tr 'A-F' 'a-f')
    if ! valid_fingerprint "$_pff_fp"; then
        return 2
    fi
    printf '%s' "$_pff_fp"
}

prepare_pem_request() {
    _ppr_req=$1
    PEM_ERR_CODE=''
    PEM_ERR_MSG=''
    rm -f "$PEM_REQUEST_FILE" "$PEM_REQUEST_FILE.$$"
    if ! "$JQ" -e '(.pem | type) == "string" and ((.pem | length) > 0) and ((.pem | test("^[[:space:]]*$")) | not)' "$_ppr_req" >/dev/null 2>&1; then
        PEM_ERR_CODE=invalid_input
        PEM_ERR_MSG='Invalid pem field: a non-empty PEM public key string is required.'
        return 1
    fi
    if ! "$JQ" -r '.pem' "$_ppr_req" > "$PEM_REQUEST_FILE.$$" 2>/dev/null; then
        rm -f "$PEM_REQUEST_FILE.$$"
        PEM_ERR_CODE=invalid_input
        PEM_ERR_MSG='Invalid pem field.'
        return 1
    fi
    chmod 600 "$PEM_REQUEST_FILE.$$" 2>/dev/null || :
    _ppr_size=$(wc -c < "$PEM_REQUEST_FILE.$$" 2>/dev/null | tr -d ' ')
    case $_ppr_size in ''|*[!0-9]*) _ppr_size=0 ;; esac
    if [ "$_ppr_size" -le 0 ] || [ "$_ppr_size" -gt 65536 ] 2>/dev/null; then
        rm -f "$PEM_REQUEST_FILE.$$"
        PEM_ERR_CODE=invalid_input
        PEM_ERR_MSG='PEM public key is empty or too large.'
        return 1
    fi
    if [ -z "$SOURCES_HELPER_PATH" ] || [ ! -r "$SOURCES_HELPER_PATH" ]; then
        rm -f "$PEM_REQUEST_FILE.$$"
        PEM_ERR_CODE=invalid_input
        PEM_ERR_MSG='PEM provisioning is unsupported: source helper is unavailable.'
        return 1
    fi
    _ppr_open=$(find_cmd openssl 2>/dev/null) || _ppr_open=''
    if [ -z "$_ppr_open" ]; then
        rm -f "$PEM_REQUEST_FILE.$$"
        PEM_ERR_CODE=invalid_input
        PEM_ERR_MSG='PEM provisioning is unsupported: OpenSSL is unavailable.'
        return 1
    fi
    if ! "$_ppr_open" pkey -pubin -in "$PEM_REQUEST_FILE.$$" -outform DER -out "$lock/pemder.check.$$" 2>/dev/null; then
        rm -f "$PEM_REQUEST_FILE.$$" "$lock/pemder.check.$$"
        PEM_ERR_CODE=invalid_input
        PEM_ERR_MSG='Invalid PEM public key.'
        return 1
    fi
    rm -f "$lock/pemder.check.$$"
    mv -f "$PEM_REQUEST_FILE.$$" "$PEM_REQUEST_FILE" || {
        rm -f "$PEM_REQUEST_FILE.$$"
        PEM_ERR_CODE=internal_error
        PEM_ERR_MSG='Cannot stage PEM public key.'
        return 1
    }
    chmod 600 "$PEM_REQUEST_FILE" 2>/dev/null || :
    return 0
}

pem_url_source_id() {
    _pui_url=$1
    [ -n "$SOURCES_HELPER_PATH" ] && [ -r "$SOURCES_HELPER_PATH" ] || return 1
    ROOT="$ROOT" RUN="$RUN" JQ="$JQ" NACTOPUS_SOURCES_MAIN=0 \
        sh -c '
            . "$1" >/dev/null 2>&1 || exit 1
            _u=$(normalize_source_url "$2" 2>/dev/null) || exit 1
            derive_source_id "$_u" 2>/dev/null || exit 1
        ' _ "$SOURCES_HELPER_PATH" "$_pui_url" 2>/dev/null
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
    _qa_id=$1 _qa_act=$2 _qa_pkg=$3 _qa_sid=$4 _qa_inc=${5:-}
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
        --arg inc "$_qa_inc" \
        'if any(.[]; .action == $action and .package == $pkg)
         then .
         else . + [{id:$id, action:$action, package:$pkg, source_id:$sid, status:"queued"} +
             (if $inc == "" then {} elif $inc == "false" then {include_self:false} else {include_self:true} end)]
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

ensure_last_result_file() {
    if [ ! -r "$LAST_RESULT_FILE" ] || ! "$JQ" -se 'length == 1 and ((.[0] == null) or (.[0] | type == "object"))' "$LAST_RESULT_FILE" >/dev/null 2>&1; then
        printf 'null\n' > "$LAST_RESULT_FILE" 2>/dev/null || :
    fi
}

set_last_result_null() {
    printf 'null\n' > "$LAST_RESULT_FILE.$$" 2>/dev/null &&
        mv -f "$LAST_RESULT_FILE.$$" "$LAST_RESULT_FILE" 2>/dev/null || :
}

set_result_simple() {
    _sr_id=$1 _sr_ok=$2 _sr_code=$3 _sr_msg=$4 _sr_data=${5:-}
    [ -n "$_sr_data" ] || _sr_data='{}'
    if ! "$JQ" -cn --arg id "$_sr_id" --argjson ok "$_sr_ok" --arg code "$_sr_code" \
        --arg message "$_sr_msg" --argjson data "$_sr_data" \
        '{id:$id,ok:$ok,code:$code,message:$message,data:$data}' \
        > "$LAST_RESULT_FILE.$$" 2>/dev/null; then
        "$JQ" -cn --arg id "$_sr_id" --argjson ok "$_sr_ok" --arg code "$_sr_code" \
            --arg message "$_sr_msg" \
            '{id:$id,ok:$ok,code:$code,message:$message,data:{}}' \
            > "$LAST_RESULT_FILE.$$" 2>/dev/null || return 1
    fi
    mv -f "$LAST_RESULT_FILE.$$" "$LAST_RESULT_FILE"
}

install_last_result() {
    _ilr_id=$1 _ilr_norm=$2
    if "$JQ" -c --arg id "$_ilr_id" '
        . as $x | {
            id: $id,
            ok: ($x.ok == true),
            code: (if ($x.code | type) == "string" then $x.code else (if $x.ok == true then "ok" else "error" end) end),
            message: (if ($x.message | type) == "string" then $x.message else "" end),
            data: (if ($x.data | type) == "object" then $x.data else {} end)
        }' "$_ilr_norm" > "$LAST_RESULT_FILE.$$" 2>/dev/null &&
        mv -f "$LAST_RESULT_FILE.$$" "$LAST_RESULT_FILE"; then
        return 0
    fi
    rm -f "$LAST_RESULT_FILE.$$"
    set_result_simple "$_ilr_id" false error 'Invalid command response.' '{}'
}

reject_request_now() {
    _rr_id=$1 _rr_act=$2 _rr_code=$3 _rr_msg=$4 _rr_data=${5:-}
    [ -n "$_rr_data" ] || _rr_data='{}'
    set_result_simple "$_rr_id" false "$_rr_code" "$_rr_msg" "$_rr_data"
    last_id=$_rr_id
    last_action=$_rr_act
    last_ok=false
    last_err=$_rr_msg
    last_status=$_rr_msg
    publish_state "$last_status" "$last_id" "$last_action" "$last_ok" "$last_err"
}

normalize_cli_result() {
    _ncr_out=$1 _ncr_err=$2 _ncr_rc=$3 _ncr_dest=$4
    case $_ncr_rc in ''|*[!0-9]*) _ncr_rc=1 ;; esac
    _ncr_raw='null'
    if _ncr_try=$("$JQ" -cs 'if length >= 1 and (.[-1] | type) == "object" then .[-1] else null end' "$_ncr_out" 2>/dev/null) &&
        [ -n "$_ncr_try" ] && [ "$_ncr_try" != null ]; then
        _ncr_raw=$_ncr_try
    elif _ncr_try=$("$JQ" -cs 'if length >= 1 and (.[-1] | type) == "object" then .[-1] else null end' "$_ncr_err" 2>/dev/null) &&
        [ -n "$_ncr_try" ] && [ "$_ncr_try" != null ]; then
        _ncr_raw=$_ncr_try
    fi
    printf '%s\n' "$_ncr_raw" > "$_ncr_dest.raw.$$" 2>/dev/null || printf 'null\n' > "$_ncr_dest.raw.$$"
    "$JQ" -Rs '.' "$_ncr_err" > "$_ncr_dest.err.$$" 2>/dev/null || printf '""\n' > "$_ncr_dest.err.$$"
    if ! "$JQ" -n --argjson rc "$_ncr_rc" \
        --slurpfile raw "$_ncr_dest.raw.$$" \
        --slurpfile ej "$_ncr_dest.err.$$" '
        ($raw[0]) as $r |
        (if ($r | type) == "object" then $r else {} end) as $o |
        (($ej[0] // "") | gsub("^[[:space:]]+|[[:space:]]+$"; "")) as $err |
        (($rc == 0) and (if ($o | has("ok")) and (($o.ok | type) == "boolean") then $o.ok else true end)) as $ok |
        (if ($o | has("code")) and (($o.code | type) == "string") and (($o.code | length) > 0) then $o.code
         elif ($o | has("error_code")) and (($o.error_code | type) == "string") and (($o.error_code | length) > 0) then $o.error_code
         elif $ok then "ok" else "error" end) as $code |
        (if ($o | has("message")) and (($o.message | type) == "string") and (($o.message | length) > 0) then $o.message
         elif ($o | has("error")) and (($o.error | type) == "string") and (($o.error | length) > 0) then $o.error
         elif $ok then ""
         elif ($err | length) > 0 then $err
         else "Action failed." end) as $msg |
        (if ($o | has("data")) and (($o.data | type) == "object") then $o.data
         elif ($o | length) > 0 then ($o | del(.ok,.code,.error_code,.message,.error) | if type == "object" then . else {} end)
         else {} end) as $data |
        {ok: $ok, code: $code, message: $msg, data: $data}
    ' > "$_ncr_dest" 2>/dev/null; then
        "$JQ" -cn --argjson rc "$_ncr_rc" \
            '{ok:($rc==0),code:(if $rc==0 then "ok" else "error" end),message:(if $rc==0 then "" else "Action failed." end),data:{}}' \
            > "$_ncr_dest" 2>/dev/null || printf '{"ok":false,"code":"error","message":"Action failed.","data":{}}\n' > "$_ncr_dest"
    fi
    rm -f "$_ncr_dest.raw.$$" "$_ncr_dest.err.$$"
}

launch_write_result() { # token ok code message data-json
    _lwr_token=$1 _lwr_ok=$2 _lwr_code=$3 _lwr_msg=$4 _lwr_data=${5:-'{}'}
    valid_launch_token "$_lwr_token" || return 1
    _lwr_dest=$LAUNCH_RESULT_ROOT/$_lwr_token.json
    "$JQ" -cn --arg id "$_lwr_token" --argjson ok "$_lwr_ok" --arg code "$_lwr_code" \
        --arg message "$_lwr_msg" --argjson data "$_lwr_data" --argjson created "$(date +%s)" \
        '{id:$id,ok:$ok,code:$code,message:$message,data:$data,created:$created}' \
        > "$LAUNCH_RESULT_ROOT/.$_lwr_token.json.tmp.$$" 2>/dev/null || return 1
    chmod 644 "$LAUNCH_RESULT_ROOT/.$_lwr_token.json.tmp.$$" 2>/dev/null || :
    mv -f "$LAUNCH_RESULT_ROOT/.$_lwr_token.json.tmp.$$" "$_lwr_dest" 2>/dev/null || {
        rm -f "$LAUNCH_RESULT_ROOT/.$_lwr_token.json.tmp.$$"
        return 1
    }
}

launch_write_normalized() { # token normalized-cli-result
    _lwn_token=$1 _lwn_norm=$2
    valid_launch_token "$_lwn_token" || return 1
    "$JQ" -c --arg id "$_lwn_token" --argjson created "$(date +%s)" \
        '. + {id:$id,created:$created}' "$_lwn_norm" \
        > "$LAUNCH_RESULT_ROOT/.$_lwn_token.json.tmp.$$" 2>/dev/null || {
        launch_write_result "$_lwn_token" false error 'Invalid launch command response.' '{}'
        return 1
    }
    chmod 644 "$LAUNCH_RESULT_ROOT/.$_lwn_token.json.tmp.$$" 2>/dev/null || :
    mv -f "$LAUNCH_RESULT_ROOT/.$_lwn_token.json.tmp.$$" "$LAUNCH_RESULT_ROOT/$_lwn_token.json" 2>/dev/null || {
        rm -f "$LAUNCH_RESULT_ROOT/.$_lwn_token.json.tmp.$$"
        return 1
    }
}

release_launch_token() { # token; retries stay in RAM until the mutation lock is free
    _rlt_token=$1
    _rlt_marker=$LAUNCH_RESULT_ROOT/.release-$_rlt_token
    if sh "$PKG" release-launch "$_rlt_token" >/dev/null 2>&1; then
        rm -f "$_rlt_marker" "$LAUNCH_RESULT_ROOT/$_rlt_token.json"
        return 0
    fi
    : > "$_rlt_marker" 2>/dev/null || :
    return 1
}

retry_launch_releases() {
    [ -z "$worker_pid" ] && [ -z "$launch_pid" ] || return 0
    # The daemon runs with `set -f`; do not rely on shell glob expansion here.
    find "$LAUNCH_RESULT_ROOT" -type f -name '.release-*' -print 2>/dev/null |
        while IFS= read -r _rlr_marker; do
            _rlr_token=${_rlr_marker##*.release-}
            valid_launch_token "$_rlr_token" || { rm -f "$_rlr_marker"; continue; }
            if [ -n "$launch_pid" ] && [ "$launch_token" = "$_rlr_token" ]; then
                continue
            fi
            release_launch_token "$_rlr_token" || :
        done
}

prune_launch_leases() {
    [ -z "$worker_pid" ] && [ -z "$launch_pid" ] || return 0
    _pll_now=$(date +%s)
    case $_pll_now in ''|*[!0-9]*) return 0 ;; esac
    if [ $((_pll_now - last_launch_prune_ts)) -lt 60 ] 2>/dev/null; then
        return 0
    fi
    # The first pass is deliberately delayed: a restarted daemon gives active
    # AppHosts a heartbeat opportunity before stale leases can be collected.
    last_launch_prune_ts=$_pll_now
    sh "$PKG" prune-launch >/dev/null 2>&1 || :
}

reap_launch_worker() {
    [ -n "$launch_pid" ] || return 0
    if kill -0 "$launch_pid" 2>/dev/null; then
        return 0
    fi
    wait "$launch_pid" 2>/dev/null || :
    _rlw_token=$launch_token
    _rlw_release=$launch_release_requested
    _rlw_rc=$(cat "$LAUNCH_RESULT_ROOT/.$_rlw_token.rc" 2>/dev/null || printf '1')
    case $_rlw_rc in ''|*[!0-9]*) _rlw_rc=1 ;; esac
    _rlw_norm=$LAUNCH_RESULT_ROOT/.$_rlw_token.norm
    normalize_cli_result "$LAUNCH_RESULT_ROOT/.$_rlw_token.out" \
        "$LAUNCH_RESULT_ROOT/.$_rlw_token.err" "$_rlw_rc" "$_rlw_norm"
    launch_write_normalized "$_rlw_token" "$_rlw_norm" || :
    if [ "$_rlw_release" = true ]; then
        release_launch_token "$_rlw_token" || :
    fi
    rm -f "$LAUNCH_RESULT_ROOT/.$_rlw_token.out" "$LAUNCH_RESULT_ROOT/.$_rlw_token.err" \
        "$LAUNCH_RESULT_ROOT/.$_rlw_token.rc" "$_rlw_norm" "$_rlw_norm.raw.$$" "$_rlw_norm.err.$$"
    launch_pid=''
    launch_token=''
    launch_package=''
    launch_release_requested=false
    return 1
}

start_launch_prepare() { # token package
    _slp_token=$1 _slp_pkg=$2
    if [ -n "$launch_pid" ] || [ -n "$worker_pid" ]; then
        launch_write_result "$_slp_token" false busy 'Another operation is in progress; try launching again.' '{}'
        return 1
    fi
    rm -f "$LAUNCH_RESULT_ROOT/$_slp_token.json" "$LAUNCH_RESULT_ROOT/.release-$_slp_token" \
        "$LAUNCH_RESULT_ROOT/.$_slp_token.out" "$LAUNCH_RESULT_ROOT/.$_slp_token.err" \
        "$LAUNCH_RESULT_ROOT/.$_slp_token.rc" "$LAUNCH_RESULT_ROOT/.$_slp_token.norm"
    launch_token=$_slp_token
    launch_package=$_slp_pkg
    launch_release_requested=false
    (
        sh "$PKG" prepare-launch "$_slp_token" "$_slp_pkg" \
            > "$LAUNCH_RESULT_ROOT/.$_slp_token.out" 2> "$LAUNCH_RESULT_ROOT/.$_slp_token.err"
        printf '%s\n' "$?" > "$LAUNCH_RESULT_ROOT/.$_slp_token.rc"
    ) &
    launch_pid=$!
    return 0
}

handle_launch_request() {
    [ -s "$LAUNCH_REQUEST_FILE" ] || return 0
    _hlr_request=$lock/launch-request
    dd if="$LAUNCH_REQUEST_FILE" of="$_hlr_request" bs=1 count=16385 2>/dev/null || exit 1
    _hlr_size=$(wc -c < "$_hlr_request" | tr -d ' ')
    if [ "$_hlr_size" -gt 16384 ] 2>/dev/null; then
        launch_bad_req_ticks=0
        : > "$LAUNCH_REQUEST_FILE"
        _did_work=true
        return 0
    fi
    if ! "$JQ" -se 'length == 1 and (.[0] | type == "object")' "$_hlr_request" >/dev/null 2>&1; then
        if [ "$launch_bad_req_ticks" = 0 ]; then
            launch_bad_req_ticks=1
            sleep 1
            return 0
        fi
        launch_bad_req_ticks=0
        : > "$LAUNCH_REQUEST_FILE"
        _did_work=true
        return 0
    fi
    launch_bad_req_ticks=0
    : > "$LAUNCH_REQUEST_FILE"
    _did_work=true
    _hlr_id=$("$JQ" -r '.id | if type == "string" and (test("[\\r\\n\\x00]") | not) then . else "" end' "$_hlr_request" 2>/dev/null)
    _hlr_action=$("$JQ" -r '.action | if type == "string" then . else "" end' "$_hlr_request" 2>/dev/null)
    _hlr_pkg=$("$JQ" -r '.package | if type == "string" then . else "" end' "$_hlr_request" 2>/dev/null)
    _hlr_token=$("$JQ" -r '.token | if type == "string" then . else "" end' "$_hlr_request" 2>/dev/null)
    if "$JQ" -e 'has("path") or has("url") or has("source_path") or has("root") or has("generation")' "$_hlr_request" >/dev/null 2>&1; then
        if valid_launch_token "$_hlr_token"; then
            launch_write_result "$_hlr_token" false invalid_input 'Client-supplied launch paths and generations are not accepted.' '{}'
        fi
        rm -f "$_hlr_request"
        return 0
    fi
    if ! valid_launch_token "$_hlr_token" || ! valid_token "$_hlr_id" || [ "${#_hlr_id}" -gt 160 ] 2>/dev/null; then
        if valid_launch_token "$_hlr_token"; then
            launch_write_result "$_hlr_token" false invalid_input 'Invalid launcher request.' '{}'
        fi
        rm -f "$_hlr_request"
        return 0
    fi
    case $_hlr_action in
        prepare_launch)
            if [ "$_hlr_id" != "prepare-$_hlr_token" ] || ! valid_id "$_hlr_pkg"; then
                launch_write_result "$_hlr_token" false invalid_input 'Invalid launch preparation request.' '{}'
            elif [ ! -f "$LAUNCH_RESULT_ROOT/$_hlr_token.json" ]; then
                start_launch_prepare "$_hlr_token" "$_hlr_pkg" || :
            fi ;;
        heartbeat_launch)
            case $_hlr_id in
                "heartbeat-$_hlr_token-"*) sh "$PKG" heartbeat-launch "$_hlr_token" >/dev/null 2>&1 || : ;;
                *) launch_write_result "$_hlr_token" false invalid_input 'Invalid launch heartbeat request.' '{}' ;;
            esac ;;
        release_launch)
            case $_hlr_id in
                "release-$_hlr_token-"*)
                    if [ -n "$launch_pid" ] && [ "$launch_token" = "$_hlr_token" ]; then
                        launch_release_requested=true
                    elif [ -n "$launch_pid" ] || [ -n "$worker_pid" ]; then
                        : > "$LAUNCH_RESULT_ROOT/.release-$_hlr_token" 2>/dev/null || :
                    else
                        release_launch_token "$_hlr_token" || :
                    fi ;;
                *) launch_write_result "$_hlr_token" false invalid_input 'Invalid launch release request.' '{}' ;;
            esac ;;
        *)
            launch_write_result "$_hlr_token" false invalid_input 'Unknown launcher request.' '{}' ;;
    esac
    rm -f "$_hlr_request"
    return 0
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
            last_ack_id:"",active_job:null,prompt:null,queue:[],
            self_update:{current_version:$ver,available:false,version:"",changelog:"",requires_reboot:false,checked:false,applied_version:"",error:""},
            update_prompt:{pending:false,dismissed:false,checked_this_boot:false,self_update:{available:false,version:"",changelog:""},package_updates:[],total_count:0},
            media_cache:{},sources:[],catalog:[],installed:[],last_result:null
        }' > "$_snap"
    fi
    ensure_last_result_file

    _now_ts=$(date +%s)
    case $_now_ts in ''|*[!0-9]*) _now_ts=0 ;; esac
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
                '{id:$id,action:$action,package:$pkg,source_id:$sid,phase:"running",percent:5,detail:$detail,step_index:0,step_total:0,elapsed_s:0}')
        fi
    elif [ -n "$worker_pid" ]; then
        # Worker exited; keep busy=true until reap_worker finishes reading rc/err
        _busy_flag=true
        _busy_pkg=$worker_pkg
        if [ -r "$PROGRESS_FILE" ] && "$JQ" -se 'length == 1 and (.[0] | type == "object")' "$PROGRESS_FILE" >/dev/null 2>&1; then
            _active_job=$(cat "$PROGRESS_FILE")
        fi
    fi
    _active_job=$(enrich_active_job_json "$_active_job" "$_now_ts")
    _prompt_json=$(read_active_prompt_json)

    _queue_json=$(cat "$QUEUE_FILE" 2>/dev/null || printf '[]')
    "$JQ" \
        --argjson now "$_now_ts" \
        --argjson busy_flag "$_busy_flag" \
        --arg busy "$_busy_pkg" \
        --arg status "$_status" \
        --arg ack "$last_ack_id" \
        --arg rid "$_rid" \
        --arg ract "$_ract" \
        --argjson rok "$_rok" \
        --arg rerr "$_rerr" \
        --argjson active_job "$_active_job" \
        --argjson prompt "$_prompt_json" \
        --argjson queue "$_queue_json" \
        --slurpfile lr "$LAST_RESULT_FILE" \
        '. + {
            heartbeat_ts: $now,
            nand_minimal: true,
            busy: $busy_flag,
            busy_pkg: $busy,
            last_ack_id: $ack,
            active_job: $active_job,
            prompt: $prompt,
            queue: $queue,
            last_status: $status,
            last_request: { id: $rid, action: $ract, ok: $rok, error: $rerr },
            last_result: (if (($lr | length) > 0) and (($lr[0] == null) or (($lr[0] | type) == "object")) then $lr[0] else null end)
        }
        | .sources = ((.sources // []) | map(
            if type == "object" then . + {
                stale: (if has("stale") then .stale else false end),
                last_success: (if has("last_success") then .last_success else null end),
                last_attempt: (if has("last_attempt") then .last_attempt else null end),
                error_code: (if has("error_code") then .error_code else null end),
                http_status: (if has("http_status") then .http_status else null end),
                install_allowed: (if (.install_allowed | type) == "boolean" then .install_allowed else false end),
                trusted_unsigned: (if (.trusted_unsigned | type) == "boolean" then .trusted_unsigned else false end)
            } else . end))
        | .installed = ((.installed // []) | map(
            if type == "object" then . + {
                launchable: (if has("launchable") then .launchable else false end),
                entrypoint: (if has("entrypoint") then .entrypoint else null end)
            } else . end))' "$_snap" > "$RUN/state.json.new" \
        && chmod 644 "$RUN/state.json.new" \
        && mv -f "$RUN/state.json.new" "$RUN/state.json"
    rm -f "$_snap"
}

# Acknowledge a consumed request immediately without waiting for a full
# snapshot or background worker. Keeps last_ack_id visible to the UI promptly
# even if snapshot generation is slow or fails transiently.
publish_ack_state() {
    _pas_id=$1
    [ -n "$_pas_id" ] || return 0
    [ -f "$RUN/state.json" ] && [ ! -L "$RUN/state.json" ] || return 0
    _pas_tmp=$RUN/state.json.ack.$$
    if "$JQ" --arg ack "$_pas_id" --argjson now "$(date +%s)" '
        .last_ack_id = $ack | .heartbeat_ts = $now
    ' "$RUN/state.json" > "$_pas_tmp" 2>/dev/null; then
        chmod 644 "$_pas_tmp" 2>/dev/null && mv -f "$_pas_tmp" "$RUN/state.json" 2>/dev/null || rm -f "$_pas_tmp"
    else
        rm -f "$_pas_tmp"
    fi
}

# Publish the running transition without waiting for a full package snapshot.
# launch_worker calls this after initializing progress/result state and before
# forking, so worker code starts only after busy state is atomically visible.
publish_worker_start_state() {
    [ -f "$RUN/state.json" ] && [ ! -L "$RUN/state.json" ] || return 0
    _pws_tmp=$RUN/state.json.start.$$
    if [ -r "$PROGRESS_FILE" ] && "$JQ" -se 'length == 1 and (.[0] | type == "object")' "$PROGRESS_FILE" >/dev/null 2>&1; then
        _pws_active=$(cat "$PROGRESS_FILE")
    else
        _pws_active=$("$JQ" -cn \
            --arg id "$worker_id" \
            --arg action "$worker_action" \
            --arg pkg "$worker_pkg" \
            --arg sid "$worker_source_id" \
            --arg detail "Running ${worker_action}..." \
            '{id:$id,action:$action,package:$pkg,source_id:$sid,phase:"running",percent:5,detail:$detail,step_index:0,step_total:0,elapsed_s:0}')
    fi
    _pws_now=$(date +%s)
    case $_pws_now in ''|*[!0-9]*) _pws_now=0 ;; esac
    _pws_active=$(enrich_active_job_json "$_pws_active" "$_pws_now")
    if "$JQ" \
        --argjson now "$_pws_now" \
        --arg ack "$last_ack_id" \
        --arg id "$worker_id" \
        --arg action "$worker_action" \
        --arg pkg "$worker_pkg" \
        --arg status "$last_status" \
        --argjson active "$_pws_active" \
        '. + {
            heartbeat_ts: $now,
            busy: true,
            busy_pkg: $pkg,
            active_job: $active,
            last_ack_id: $ack,
            last_status: $status,
            last_request: {id:$id,action:$action,ok:true,error:""},
            last_result: null
        }' "$RUN/state.json" > "$_pws_tmp" 2>/dev/null; then
        chmod 644 "$_pws_tmp" 2>/dev/null && mv -f "$_pws_tmp" "$RUN/state.json" 2>/dev/null || rm -f "$_pws_tmp"
    else
        rm -f "$_pws_tmp"
    fi
}

run_gate_worker() {
    _gw_pout=$w_result.plan
    _gw_perr=$w_err.plan
    _gw_pnorm=$w_result.plan.norm
    rm -f "$_gw_pout" "$_gw_perr" "$_gw_pnorm" "$lock/worker.legacy" "$lock/worker.plan-unsupported"
    if [ "$w_gate_op" = update_all ]; then
        sh "$PKG" plan update_all >"$_gw_pout" 2>"$_gw_perr"
    elif [ -n "$w_gate_sid" ]; then
        sh "$PKG" plan "$w_gate_op" "$w_gate_pkg" "$w_gate_sid" >"$_gw_pout" 2>"$_gw_perr"
    else
        sh "$PKG" plan "$w_gate_op" "$w_gate_pkg" >"$_gw_pout" 2>"$_gw_perr"
    fi
    _gw_prc=$?
    if [ "$_gw_prc" != 0 ] && [ ! -s "$_gw_pout" ] &&
        grep -qx 'Unknown command\.' "$_gw_perr" 2>/dev/null; then
        if [ "$w_gate_op" = update_all ]; then
            : > "$lock/worker.plan-unsupported"
            printf '1\n' > "$w_rc"
            rm -f "$_gw_pout" "$_gw_perr" "$_gw_pnorm"
            return 0
        fi
        : > "$lock/worker.legacy"
        case $w_gate_op in
            install)
                if [ -n "$w_gate_sid" ]; then
                    sh "$PKG" install "$w_gate_pkg" "$w_gate_sid" >"$w_result" 2>"$w_err"
                else
                    sh "$PKG" install "$w_gate_pkg" >"$w_result" 2>"$w_err"
                fi ;;
            update)
                sh "$PKG" update "$w_gate_pkg" >"$w_result" 2>"$w_err" ;;
            uninstall)
                sh "$PKG" uninstall "$w_gate_pkg" >"$w_result" 2>"$w_err" ;;
            enable)
                sh "$PKG" enable "$w_gate_pkg" >"$w_result" 2>"$w_err" ;;
            disable)
                sh "$PKG" disable "$w_gate_pkg" >"$w_result" 2>"$w_err" ;;
            *)
                printf '{"ok":false,"code":"invalid_input","message":"Unsupported mutation.","data":{}}\n' >"$w_result"
                false ;;
        esac
        printf '%s\n' "$?" > "$w_rc"
        rm -f "$_gw_pout" "$_gw_perr" "$_gw_pnorm"
        return 0
    fi
    normalize_cli_result "$_gw_pout" "$_gw_perr" "$_gw_prc" "$_gw_pnorm"
    _gw_ok=$("$JQ" -r '.ok' "$_gw_pnorm" 2>/dev/null)
    if [ "$_gw_ok" != true ]; then
        cp "$_gw_pnorm" "$w_result" 2>/dev/null ||
            printf '{"ok":false,"code":"error","message":"Planning failed.","data":{}}\n' > "$w_result"
        : > "$w_err"
        printf '1\n' > "$w_rc"
        rm -f "$_gw_pout" "$_gw_perr" "$_gw_pnorm"
        return 0
    fi
    if [ "$w_gate_op" = update ] || [ "$w_gate_op" = update_all ]; then
        _gw_reset_confirm=$("$JQ" -r '
            ((((.data.resolution.settings_resets // []) | type) == "array") and (((.data.resolution.settings_resets // []) | length) > 0)) or
            (([(.data.warnings // [])[] | select(type == "string" and startswith("Settings reset for"))] | length) > 0)
        ' "$_gw_pnorm" 2>/dev/null)
        if [ "$_gw_reset_confirm" = true ]; then
            "$JQ" -c '{ok:false,code:"confirmation_required",message:"Confirmation required: settings were removed or are incompatible and must be reset by an approved plan.",data:{steps:(.data.steps // []),requires_reboot:(.data.requires_reboot // false),warnings:(.data.warnings // []),settings_resets:(.data.resolution.settings_resets // [])}}' "$_gw_pnorm" > "$w_result"
            : > "$w_err"
            printf '1\n' > "$w_rc"
            rm -f "$_gw_pout" "$_gw_perr" "$_gw_pnorm"
            return 0
        fi
    fi
    if [ "$w_gate_op" = update_all ]; then
        _gw_has_steps=$("$JQ" -r 'if (.data.steps | type) == "array" and ((.data.steps | length) > 0) then "true" else "false" end' "$_gw_pnorm" 2>/dev/null)
        if [ "$_gw_has_steps" != true ]; then
            "$JQ" -c '{ok:true,code:"ok",message:"",data:(.data // {})}' "$_gw_pnorm" > "$w_result"
            : > "$w_err"
            printf '0\n' > "$w_rc"
            rm -f "$_gw_pout" "$_gw_perr" "$_gw_pnorm"
            return 0
        fi
    else
        _gw_steps_len=$("$JQ" -r 'if (.data.steps | type) == "array" then (.data.steps | length) else -1 end' "$_gw_pnorm" 2>/dev/null)
        if { [ "$w_gate_op" = enable ] || [ "$w_gate_op" = disable ]; } && [ "$_gw_steps_len" = 0 ]; then
            "$JQ" -c '{ok:true,code:"ok",message:"",data:{steps:[],requires_reboot:(.data.requires_reboot // false),warnings:(.data.warnings // []),applied:[],rolled_back:false}}' "$_gw_pnorm" > "$w_result"
            : > "$w_err"
            printf '0\n' > "$w_rc"
            rm -f "$_gw_pout" "$_gw_perr" "$_gw_pnorm"
            return 0
        fi
        _gw_match=$("$JQ" -r --arg op "$w_gate_op" --arg pkg "$w_gate_pkg" --arg sid "$w_gate_sid" '
            if (.data.steps | type) == "array" and ((.data.steps | length) == 1) then
                .data.steps[0] as $s |
                if ($s.action == $op) and ($s.pkg == $pkg) and (($sid == "") or ($s.source_id == $sid)) then "true" else "false" end
            else "false" end' "$_gw_pnorm" 2>/dev/null)
        if [ "$_gw_match" != true ]; then
            "$JQ" -c '{ok:false,code:"confirmation_required",message:"Confirmation required for additional changes. Request and approve a plan first.",data:{steps:(.data.steps // []),requires_reboot:(.data.requires_reboot // false),warnings:(.data.warnings // [])}}' "$_gw_pnorm" > "$w_result"
            : > "$w_err"
            printf '1\n' > "$w_rc"
            rm -f "$_gw_pout" "$_gw_perr" "$_gw_pnorm"
            return 0
        fi
    fi
    _gw_token=$("$JQ" -r '.data.plan_token // ""' "$_gw_pnorm" 2>/dev/null)
    if ! valid_token "$_gw_token"; then
        printf '{"ok":false,"code":"invalid_input","message":"Planner did not return a valid plan token.","data":{}}\n' > "$w_result"
        : > "$w_err"
        printf '1\n' > "$w_rc"
        rm -f "$_gw_pout" "$_gw_perr" "$_gw_pnorm"
        return 0
    fi
    rm -f "$w_result" "$w_err"
    sh "$PKG" apply-plan "$_gw_token" > "$w_result" 2> "$w_err"
    printf '%s\n' "$?" > "$w_rc"
    rm -f "$_gw_pout" "$_gw_perr" "$_gw_pnorm"
}

run_pem_worker() {
    _rpw_id=''
    if [ -n "$worker_pem_token" ]; then
        _rpw_tokdir=${SOURCES_TOKEN_DIR:-${NACTOPUS_SOURCE_TOKEN_DIR:-$RUN/source-tokens}}
        _rpw_tokfile=$_rpw_tokdir/$worker_pem_token.json
        if [ -f "$_rpw_tokfile" ] && [ ! -L "$_rpw_tokfile" ]; then
            _rpw_id=$("$JQ" -r '.source_id // ""' "$_rpw_tokfile" 2>/dev/null || :)
        fi
    fi
    if ! valid_id "$_rpw_id" && [ -n "$worker_pem_url" ]; then
        _rpw_id=$(pem_url_source_id "$worker_pem_url" 2>/dev/null || :)
        _rpw_id=$(printf '%s' "$_rpw_id" | tr -d '[:space:]')
    fi
    _rpw_created=false
    _rpw_pin=''
    if valid_id "$_rpw_id" && [ -d "$ROOT/etc" ] && [ ! -L "$ROOT/etc" ]; then
        if [ ! -e "$ROOT/etc/keys" ] || [ ! -L "$ROOT/etc/keys" ]; then
            mkdir -p "$ROOT/etc/keys" 2>/dev/null || :
        fi
        if [ -d "$ROOT/etc/keys" ] && [ ! -L "$ROOT/etc/keys" ]; then
            _rpw_pin=$ROOT/etc/keys/$_rpw_id.pub
            if [ -e "$_rpw_pin" ] || [ -L "$_rpw_pin" ]; then
                if [ -f "$_rpw_pin" ] && [ ! -L "$_rpw_pin" ]; then
                    _rpw_pin_fp=$(pem_fingerprint_file "$_rpw_pin" pin 2>/dev/null || :)
                    _rpw_pem_fp=$(pem_fingerprint_file "$PEM_REQUEST_FILE" req 2>/dev/null || :)
                    if [ -n "$_rpw_pin_fp" ] && [ -n "$_rpw_pem_fp" ] &&
                        [ "$_rpw_pin_fp" != "$_rpw_pem_fp" ]; then
                        printf '{"ok":false,"code":"key_changed","message":"Publisher key differs from the pinned key.","data":{}}\n' > "$w_result"
                        : > "$w_err"
                        printf '1\n' > "$w_rc"
                        return 0
                    fi
                fi
            elif [ "$worker_pem_mode" = pin ]; then
                _rpw_tmp=$ROOT/etc/keys/.ipc-pem.$$.tmp
                rm -f "$_rpw_tmp"
                if cp "$PEM_REQUEST_FILE" "$_rpw_tmp" 2>/dev/null &&
                    chmod 644 "$_rpw_tmp" 2>/dev/null &&
                    mv -f "$_rpw_tmp" "$_rpw_pin" 2>/dev/null; then
                    _rpw_created=true
                    printf '%s\n' "$_rpw_pin" > "$PEM_PIN_MARKER.$$" 2>/dev/null &&
                        mv -f "$PEM_PIN_MARKER.$$" "$PEM_PIN_MARKER" 2>/dev/null || {
                            rm -f "$_rpw_pin" "$PEM_PIN_MARKER.$$" "$PEM_PIN_MARKER"
                            _rpw_created=false
                        }
                else
                    rm -f "$_rpw_tmp"
                fi
            fi
        fi
    fi
    if [ "$worker_pem_mode" = preview ]; then
        NACTOPUS_SOURCES_HELPER="$PEM_SHIM_FILE" \
        NACTOPUS_REAL_SOURCES_HELPER="$SOURCES_HELPER_PATH" \
        NACTOPUS_IPC_PEM_MODE=preview \
        NACTOPUS_IPC_PEM_FILE="$PEM_REQUEST_FILE" \
            sh "$PKG" "$@" >"$w_result" 2>"$w_err"
        _rpw_rc=$?
    else
        sh "$PKG" "$@" >"$w_result" 2>"$w_err"
        _rpw_rc=$?
    fi
    printf '%s\n' "$_rpw_rc" > "$w_rc"
    if [ "$_rpw_created" = true ] && [ "$_rpw_rc" != 0 ]; then
        if [ -n "$_rpw_pin" ] && [ -f "$_rpw_pin" ] && [ ! -L "$_rpw_pin" ]; then
            rm -f "$_rpw_pin"
        fi
    fi
    rm -f "$PEM_PIN_MARKER" "$PEM_PIN_MARKER.$$"
    return 0
}

settings_worker_fail() {
    _swf_code=$1 _swf_msg=$2 _swf_data=${3:-'{}'}
    "$JQ" -cn --arg code "$_swf_code" --arg message "$_swf_msg" --argjson data "$_swf_data" \
        '{ok:false,code:$code,message:$message,data:$data}' > "$w_result"
    : > "$w_err"
    printf '1\n' > "$w_rc"
}

run_settings_worker() {
    _sw_pkg=$worker_settings_pkg
    _sw_approve=$worker_settings_approve
    _sw_token=$worker_settings_token
    _sw_work=$lock/settings-work.$$
    rm -rf "$_sw_work"
    mkdir -p "$_sw_work" || {
        settings_worker_fail internal_error 'Cannot create settings workspace.' '{}'
        return 0
    }
    _sw_mf=''
    if [ -r "$ROOT/packages/$_sw_pkg/manifest.json" ] && [ ! -L "$ROOT/packages/$_sw_pkg/manifest.json" ]; then
        _sw_mf=$ROOT/packages/$_sw_pkg/manifest.json
    elif [ -r "$ROOT/packages/$_sw_pkg/metadata.json" ] && [ ! -L "$ROOT/packages/$_sw_pkg/metadata.json" ]; then
        _sw_mf=$ROOT/packages/$_sw_pkg/metadata.json
    fi
    if [ -z "$_sw_mf" ]; then
        rm -rf "$_sw_work"
        settings_worker_fail invalid_input 'Package is not installed or manifest is missing.' '{}'
        return 0
    fi
    _sw_cfg=$ROOT/config/$_sw_pkg.json
    if [ -L "$_sw_cfg" ] || [ -L "$ROOT/config" ]; then
        rm -rf "$_sw_work"
        settings_worker_fail invalid_input 'Unsafe configuration path.' '{}'
        return 0
    fi
    _sw_upd=$_sw_work/updates.json
    if [ "$worker_settings_has_values" = true ]; then
        printf '%s\n' "$worker_settings_values" > "$_sw_upd"
    else
        "$JQ" -cn --arg k "$worker_settings_key" --argjson v "$worker_settings_value" '{($k): $v}' > "$_sw_upd" 2>/dev/null || {
            rm -rf "$_sw_work"
            settings_worker_fail invalid_input 'Invalid setting value.' '{}'
            return 0
        }
    fi
    if ! "$JQ" -e 'type == "object"' "$_sw_upd" >/dev/null 2>&1; then
        rm -rf "$_sw_work"
        settings_worker_fail invalid_input 'Settings values must be a JSON object.' '{}'
        return 0
    fi
    _sw_cur=$_sw_work/current.json
    if [ -r "$_sw_cfg" ] && "$JQ" -e 'type == "object"' "$_sw_cfg" >/dev/null 2>&1; then
        "$JQ" -c '.' "$_sw_cfg" > "$_sw_cur" 2>/dev/null || printf '{}\n' > "$_sw_cur"
    else
        printf '{}\n' > "$_sw_cur"
    fi
    _sw_valid_filter='
        def is_int: type == "number" and (floor == .);
        def valid_val($c; $v):
            if $c.type == "toggle" then ($v | type == "boolean")
            elif $c.type == "slider" then
                ($c.min | is_int) and ($c.max | is_int) and ($c.step | is_int) and ($c.step > 0) and ($c.min <= $c.max)
                and ($v | is_int) and ($v >= $c.min) and ($v <= $c.max) and ((($v - $c.min) % $c.step) == 0)
            elif $c.type == "select" then
                ($c.options | type == "array" and length > 0 and all(type == "string" and length > 0))
                and (($c.options | unique | length) == ($c.options | length)) and ($v | type == "string") and (($c.options | index($v)) != null)
            else false
            end;
    '
    _sw_unknown=$("$JQ" -nr --slurpfile mf "$_sw_mf" --slurpfile uf "$_sw_upd" "$_sw_valid_filter"'
        ($mf[0].settings_schema // []) as $sa |
        ($sa | map({(.key): .}) | add // {}) as $schema |
        ($uf[0] // {}) as $u |
        [ $u | keys[] as $k | select(($schema | has($k)) | not) | $k ] | join(", ")
    ' 2>/dev/null || printf '')
    if [ -n "$_sw_unknown" ]; then
        rm -rf "$_sw_work"
        settings_worker_fail invalid_input "Unknown setting key: $_sw_unknown" '{}'
        return 0
    fi
    _sw_badval=$("$JQ" -nr --slurpfile mf "$_sw_mf" --slurpfile uf "$_sw_upd" "$_sw_valid_filter"'
        ($mf[0].settings_schema // []) as $sa |
        ($sa | map({(.key): .}) | add // {}) as $schema |
        ($uf[0] // {}) as $u |
        [ $u | keys[] as $k | select(($schema | has($k)) and ((valid_val($schema[$k]; $u[$k])) | not)) | $k ] | join(", ")
    ' 2>/dev/null || printf '')
    if [ -n "$_sw_badval" ]; then
        rm -rf "$_sw_work"
        settings_worker_fail invalid_input "Invalid value for setting: $_sw_badval" '{}'
        return 0
    fi
    _sw_invalid=$("$JQ" -cn --slurpfile mf "$_sw_mf" --slurpfile cf "$_sw_cur" "$_sw_valid_filter"'
        ($mf[0].settings_schema // []) as $sa |
        ($sa | map({(.key): .}) | add // {}) as $schema |
        (if ($cf[0] | type) == "object" then $cf[0] else {} end) as $cur |
        {removed: [ $cur | keys[] as $k | select(($schema | has($k)) | not) | $k ],
         incompatible: [ $cur | keys[] as $k | select(($schema | has($k)) and ((valid_val($schema[$k]; $cur[$k])) | not)) | $k ]}
    ' 2>/dev/null || printf '{"removed":[],"incompatible":[]}')
    _sw_removed=$(printf '%s' "$_sw_invalid" | "$JQ" -c '.removed // []' 2>/dev/null || printf '[]')
    _sw_incompat=$(printf '%s' "$_sw_invalid" | "$JQ" -c '.incompatible // []' 2>/dev/null || printf '[]')
    _sw_has_invalid=false
    if [ "$_sw_removed" != '[]' ] || [ "$_sw_incompat" != '[]' ]; then
        _sw_has_invalid=true
    fi
    _sw_upd_canon=$("$JQ" -cS '.' "$_sw_upd" 2>/dev/null || printf '{}')
    _sw_cur_canon=$("$JQ" -cS '.' "$_sw_cur" 2>/dev/null || printf '{}')
    _sw_mf_canon=$("$JQ" -cS '.' "$_sw_mf" 2>/dev/null || printf '{}')
    _sw_ud=$(daemon_sha256_str "$_sw_upd_canon" su || :)
    _sw_cd=$(daemon_sha256_str "$_sw_cur_canon" sc || :)
    _sw_md=$(daemon_sha256_str "$_sw_mf_canon" sm || :)
    _sw_boot=$(daemon_boot_id 2>/dev/null || :)
    _sw_now=$(date +%s)
    case $_sw_now in ''|*[!0-9]*) _sw_now=0 ;; esac
    _sw_expires=$((_sw_now + 300))
    _sw_token_validated=false
    if [ -n "$_sw_token" ]; then
        if [ ! -f "$SETTINGS_TOKEN_FILE" ] || [ -L "$SETTINGS_TOKEN_FILE" ]; then
            rm -rf "$_sw_work"
            settings_worker_fail invalid_token 'Settings confirmation token is invalid or already used.' '{}'
            return 0
        fi
        _sw_tok_match=$("$JQ" -r --arg tok "$_sw_token" --arg pkg "$_sw_pkg" \
            --arg ud "$_sw_ud" --arg cd "$_sw_cd" --arg md "$_sw_md" --arg boot "$_sw_boot" '
            (.token == $tok) and (.pkg == $pkg) and (.updates_digest == $ud) and
            (.config_digest == $cd) and (.manifest_digest == $md) and (.boot_id == $boot)
        ' "$SETTINGS_TOKEN_FILE" 2>/dev/null || printf 'false')
        if [ "$_sw_tok_match" != true ]; then
            _sw_tok_old=$("$JQ" -r --arg tok "$_sw_token" '.token == $tok' "$SETTINGS_TOKEN_FILE" 2>/dev/null || printf 'false')
            if [ "$_sw_tok_old" = true ]; then
                rm -rf "$_sw_work"
                settings_worker_fail stale_plan 'Settings or state changed since confirmation was requested.' '{}'
            else
                rm -rf "$_sw_work"
                settings_worker_fail invalid_token 'Settings confirmation token is invalid or already used.' '{}'
            fi
            return 0
        fi
        _sw_tok_exp=$("$JQ" -r '.expires // 0' "$SETTINGS_TOKEN_FILE" 2>/dev/null || printf '0')
        case $_sw_tok_exp in ''|*[!0-9]*) _sw_tok_exp=0 ;; esac
        if [ "$_sw_now" -ge "$_sw_tok_exp" ] 2>/dev/null; then
            rm -f "$SETTINGS_TOKEN_FILE"
            rm -rf "$_sw_work"
            settings_worker_fail expired_token 'Settings confirmation token has expired.' '{}'
            return 0
        fi
        rm -f "$SETTINGS_TOKEN_FILE"
        _sw_token_validated=true
    fi
    if [ "$_sw_has_invalid" = true ] && [ "$_sw_approve" != true ]; then
        _sw_newtok=$(random_opaque_token settings) || {
            rm -rf "$_sw_work"
            settings_worker_fail internal_error 'Cannot create settings confirmation token.' '{}'
            return 0
        }
        if ! "$JQ" -n --arg token "$_sw_newtok" --arg pkg "$_sw_pkg" \
            --arg ud "$_sw_ud" --arg cd "$_sw_cd" --arg md "$_sw_md" --arg boot "$_sw_boot" \
            --argjson created "$_sw_now" --argjson expires "$_sw_expires" '
            {token:$token,pkg:$pkg,updates_digest:$ud,config_digest:$cd,
             manifest_digest:$md,boot_id:$boot,created:$created,expires:$expires,ttl:300}
        ' > "$SETTINGS_TOKEN_FILE.$$" 2>/dev/null; then
            rm -rf "$_sw_work" "$SETTINGS_TOKEN_FILE.$$"
            settings_worker_fail internal_error 'Cannot save settings confirmation token.' '{}'
            return 0
        fi
        chmod 600 "$SETTINGS_TOKEN_FILE.$$" 2>/dev/null || :
        mv -f "$SETTINGS_TOKEN_FILE.$$" "$SETTINGS_TOKEN_FILE" 2>/dev/null || {
            rm -rf "$_sw_work" "$SETTINGS_TOKEN_FILE.$$"
            settings_worker_fail internal_error 'Cannot save settings confirmation token.' '{}'
            return 0
        }
        _sw_data=$("$JQ" -cn --argjson removed "$_sw_removed" --argjson incompatible "$_sw_incompat" \
            --arg token "$_sw_newtok" '{removed:$removed,incompatible:$incompatible,confirmation_token:$token}')
        rm -rf "$_sw_work"
        settings_worker_fail confirmation_required 'Confirmation required: removed or incompatible settings will be reset.' "$_sw_data"
        return 0
    fi
    if [ "$_sw_approve" = true ] && [ -z "$_sw_token" ] && [ "$_sw_has_invalid" = true ] &&
        [ -f "$SETTINGS_TOKEN_FILE" ] && [ ! -L "$SETTINGS_TOKEN_FILE" ]; then
        _sw_challenge=$("$JQ" -r --arg pkg "$_sw_pkg" --arg ud "$_sw_ud" --arg cd "$_sw_cd" \
            --arg md "$_sw_md" --arg boot "$_sw_boot" --argjson now "$_sw_now" '
            select(.pkg == $pkg and .updates_digest == $ud and .config_digest == $cd and
                   .manifest_digest == $md and .boot_id == $boot and $now < (.expires // 0)) |
            .token // ""
        ' "$SETTINGS_TOKEN_FILE" 2>/dev/null || :)
        if [ -n "$_sw_challenge" ]; then
            _sw_data=$("$JQ" -cn --argjson removed "$_sw_removed" --argjson incompatible "$_sw_incompat" \
                --arg token "$_sw_challenge" '{removed:$removed,incompatible:$incompatible,confirmation_token:$token}')
            rm -rf "$_sw_work"
            settings_worker_fail confirmation_required 'Confirmation required: provide the confirmation token to reset settings.' "$_sw_data"
            return 0
        fi
    fi
    _sw_reset_backup=false
    if [ "$_sw_approve" = true ] && [ "$_sw_has_invalid" = true ]; then
        _sw_backup_ok=true
        if [ -f "$_sw_cfg" ]; then
            cp -p "$_sw_cfg" "$SETTINGS_BACKUP_FILE.$$" 2>/dev/null &&
                mv -f "$SETTINGS_BACKUP_FILE.$$" "$SETTINGS_BACKUP_FILE" 2>/dev/null || {
                    rm -f "$SETTINGS_BACKUP_FILE.$$"
                    _sw_backup_ok=false
                }
            if [ "$_sw_backup_ok" = true ]; then
                printf '%s\n%s\n' "$_sw_cfg" "$SETTINGS_BACKUP_FILE" > "$SETTINGS_BACKUP_META.$$" 2>/dev/null &&
                    mv -f "$SETTINGS_BACKUP_META.$$" "$SETTINGS_BACKUP_META" 2>/dev/null || {
                        rm -f "$SETTINGS_BACKUP_META.$$"
                        _sw_backup_ok=false
                    }
            fi
        fi
        if [ "$_sw_backup_ok" != true ]; then
            rm -rf "$_sw_work" "$SETTINGS_BACKUP_FILE" "$SETTINGS_BACKUP_META"
            settings_worker_fail internal_error 'Cannot back up settings before reset.' '{}'
            return 0
        fi
        _sw_base=$_sw_work/base.json
        if ! "$JQ" -cn --slurpfile mf "$_sw_mf" --slurpfile cf "$_sw_cur" "$_sw_valid_filter"'
            ($mf[0].settings_schema // []) as $sa |
            ($sa | map({(.key): .}) | add // {}) as $schema |
            (reduce $sa[] as $c ({}; . + {($c.key): $c.default})) as $defaults |
            (if ($cf[0] | type) == "object" then $cf[0] else {} end) as $cur |
            reduce ($cur | keys[]) as $k ($defaults;
                if ($schema | has($k)) and (valid_val($schema[$k]; $cur[$k])) then .[$k] = $cur[$k] else . end)
        ' > "$_sw_base" 2>/dev/null; then
            rm -rf "$_sw_work" "$SETTINGS_BACKUP_FILE" "$SETTINGS_BACKUP_META"
            settings_worker_fail invalid_input 'Cannot prepare settings reset.' '{}'
            return 0
        fi
        if ! "$JQ" -e 'type == "object"' "$_sw_base" >/dev/null 2>&1 ||
            ! cp "$_sw_base" "$_sw_cfg.$$.tmp" 2>/dev/null ||
            ! chmod 644 "$_sw_cfg.$$.tmp" 2>/dev/null ||
            ! mv -f "$_sw_cfg.$$.tmp" "$_sw_cfg" 2>/dev/null; then
            rm -f "$_sw_cfg.$$.tmp"
            rm -rf "$_sw_work"
            if [ -f "$SETTINGS_BACKUP_FILE" ]; then
                cp -p "$SETTINGS_BACKUP_FILE" "$_sw_cfg.$$.tmp" 2>/dev/null &&
                    mv -f "$_sw_cfg.$$.tmp" "$_sw_cfg" 2>/dev/null || :;
            fi
            rm -f "$SETTINGS_BACKUP_FILE" "$SETTINGS_BACKUP_META"
            settings_worker_fail internal_error 'Cannot write reset settings.' '{}'
            return 0
        fi
        _sw_reset_backup=true
    fi
    if [ "$worker_settings_has_values" = true ]; then
        sh "$PKG" set-config-json "$_sw_pkg" "$worker_settings_values" >"$w_result" 2>"$w_err"
        _sw_rc=$?
    else
        sh "$PKG" set-config "$_sw_pkg" "$worker_settings_key" "$worker_settings_value" >"$w_result" 2>"$w_err"
        _sw_rc=$?
    fi
    printf '%s\n' "$_sw_rc" > "$w_rc"
    if [ "$_sw_reset_backup" = true ]; then
        if [ "$_sw_rc" != 0 ]; then
            if [ -f "$SETTINGS_BACKUP_FILE" ]; then
                cp -p "$SETTINGS_BACKUP_FILE" "$_sw_cfg.$$.tmp" 2>/dev/null &&
                    mv -f "$_sw_cfg.$$.tmp" "$_sw_cfg" 2>/dev/null || rm -f "$_sw_cfg.$$.tmp"
            fi
        fi
        rm -f "$SETTINGS_BACKUP_FILE" "$SETTINGS_BACKUP_META"
    fi
    rm -rf "$_sw_work"
    return 0
}

execute_worker() {
    if [ "$worker_mode" = gate ]; then
        run_gate_worker
        return 0
    fi
    if [ -n "$worker_pem_mode" ]; then
        run_pem_worker "$@"
        return 0
    fi
    if [ "$worker_mode" = settings ]; then
        run_settings_worker
        return 0
    fi
    sh "$PKG" "$@" >"$w_result" 2>"$w_err"
    printf '%s\n' "$?" > "$w_rc"
}

launch_worker() {
    _sw_id=$1 _sw_action=$2 _sw_pkg=$3 _sw_sid=$4 _sw_is_boot=$5
    shift 5
    worker_id=$_sw_id
    worker_action=$_sw_action
    worker_pkg=$_sw_pkg
    worker_source_id=$_sw_sid
    worker_start_ts=$(date +%s)
    case $worker_start_ts in ''|*[!0-9]*) worker_start_ts=0 ;; esac
    worker_is_boot_check=$_sw_is_boot
    worker_mode=$w_mode
    worker_struct_action=$w_struct_action
    worker_gate_op=$w_gate_op
    worker_gate_pkg=$w_gate_pkg
    worker_gate_sid=$w_gate_sid
    worker_ua_include_self=$w_ua_include_self
    worker_ua_base=$w_ua_base
    worker_pem_mode=$w_pem_mode
    worker_pem_url=$w_pem_url
    worker_pem_token=$w_pem_token
    worker_settings_pkg=$w_settings_pkg
    worker_settings_has_values=$w_settings_has_values
    worker_settings_values=$w_settings_values
    worker_settings_key=$w_settings_key
    worker_settings_value=$w_settings_value
    worker_settings_approve=$w_settings_approve
    worker_settings_token=$w_settings_token

    w_result=$lock/worker.result
    w_err=$lock/worker.error
    w_rc=$lock/worker.rc
    rm -f "$w_result" "$w_err" "$w_rc" "$lock/worker.legacy" \
        "$lock/worker.plan-unsupported" "$w_result.plan" "$w_err.plan" "$PROGRESS_FILE"
    : > "$w_result"
    : > "$w_err"

    if [ "$worker_is_boot_check" = false ]; then
        set_last_result_null
        "$JQ" -cn \
            --arg id "$worker_id" \
            --arg action "$worker_action" \
            --arg pkg "$worker_pkg" \
            --arg sid "$worker_source_id" \
            --arg detail "Starting ${worker_action}..." \
            '{id:$id,action:$action,package:$pkg,source_id:$sid,phase:"starting",percent:5,detail:$detail,step_index:0,step_total:0,elapsed_s:0}' \
            > "$PROGRESS_FILE.$$" 2>/dev/null &&
            chmod 644 "$PROGRESS_FILE.$$" 2>/dev/null &&
            mv -f "$PROGRESS_FILE.$$" "$PROGRESS_FILE" 2>/dev/null || rm -f "$PROGRESS_FILE.$$"
    fi

    if [ "$worker_is_boot_check" = false ]; then
        last_id=$worker_id
        last_action=$worker_action
        last_ok=true
        last_err=''
        last_status="Running ${worker_action}..."
        publish_worker_start_state || :
    fi

    (
        if [ "$worker_is_boot_check" = false ]; then
            export NACTOPUS_JOB_ID="$worker_id"
            export NACTOPUS_JOB_ACTION="$worker_action"
            export NACTOPUS_JOB_PACKAGE="$worker_pkg"
            export NACTOPUS_JOB_SOURCE_ID="$worker_source_id"
            export NACTOPUS_JOB_START_TS="$worker_start_ts"
        fi
        execute_worker "$@"
    ) &
    worker_pid=$!
    w_pem_mode=''
    w_pem_url=''
    w_pem_token=''
    w_settings_pkg=''
    w_settings_has_values=false
    w_settings_values='{}'
    w_settings_key=''
    w_settings_value='null'
    w_settings_approve=false
    w_settings_token=''

    if [ "$worker_is_boot_check" = false ]; then
        publish_state "$last_status" "$last_id" "$last_action" "$last_ok" "$last_err"
    fi
}

start_worker() {
    w_mode=legacy
    w_struct_action=''
    w_gate_op=''
    w_gate_pkg=''
    w_gate_sid=''
    w_ua_include_self=false
    w_ua_base=''
    w_pem_mode=''
    w_pem_url=''
    w_pem_token=''
    launch_worker "$@"
}

start_structured_worker() {
    w_struct_action=$1
    shift
    w_mode=structured
    w_gate_op=''
    w_gate_pkg=''
    w_gate_sid=''
    w_ua_include_self=false
    w_ua_base=''
    launch_worker "$@"
}

start_gate_worker() {
    w_mode=gate
    w_struct_action=''
    w_gate_op=$5
    w_gate_pkg=$6
    w_gate_sid=$7
    w_ua_include_self=${8:-false}
    w_ua_base=${9:-}
    w_pem_mode=''
    w_pem_url=''
    w_pem_token=''
    launch_worker "$1" "$2" "$3" "$4" false
}

start_settings_worker() {
    _ssw_id=$1 _ssw_action=$2 _ssw_pkg=$3
    w_mode=settings
    w_struct_action=''
    w_gate_op=''
    w_gate_pkg=''
    w_gate_sid=''
    w_ua_include_self=false
    w_ua_base=''
    w_pem_mode=''
    w_pem_url=''
    w_pem_token=''
    w_settings_pkg=$_ssw_pkg
    w_settings_has_values=$4
    w_settings_values=$5
    w_settings_key=$6
    w_settings_value=$7
    w_settings_approve=$8
    w_settings_token=$9
    launch_worker "$_ssw_id" "$_ssw_action" "$_ssw_pkg" '' false
}

legacy_update_all_enqueue() {
    _lua_base=$1 _lua_inc_self=$2
    _snap_ua=$lock/update-all.snap
    if [ -r "$RUN/state.json" ] && "$JQ" -se 'length == 1 and (.[0] | type == "object")' "$RUN/state.json" >/dev/null 2>&1; then
        cp "$RUN/state.json" "$_snap_ua"
    else
        sh "$PKG" snapshot > "$_snap_ua" 2>/dev/null || printf '{}' > "$_snap_ua"
    fi
    _ua_list=$lock/update-all.list
    "$JQ" -r '(.installed // [])[] | select(.update_available == true) | "\(.id)\t\(.source_id // "")"' "$_snap_ua" > "$_ua_list" 2>/dev/null || : > "$_ua_list"
    while IFS='	' read -r _upkg _usid; do
        [ -n "$_upkg" ] && valid_id "$_upkg" || continue
        if [ -n "$_usid" ] && ! valid_id "$_usid"; then
            _usid=''
        fi
        queue_append_unique "${_lua_base}:${_upkg}" 'update' "$_upkg" "$_usid" || :
    done < "$_ua_list"
    if [ "$_lua_inc_self" = true ] && "$JQ" -e '(.self_update.available // false) == true' "$_snap_ua" >/dev/null 2>&1; then
        queue_append_unique "${_lua_base}:self_update" 'self_update' '' '' || :
    fi
    rm -f "$_snap_ua" "$_ua_list"
    : > "$PROMPT_DISMISSED_MARKER"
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
    _was_mode=$worker_mode
    _fin_id=$worker_id
    _fin_action=$worker_action
    _fin_inc_self=$worker_ua_include_self
    _fin_ua_base=$worker_ua_base
    _legacy_marker=false
    [ ! -e "$lock/worker.legacy" ] || _legacy_marker=true
    _plan_unsupported=false
    [ ! -e "$lock/worker.plan-unsupported" ] || _plan_unsupported=true
    _norm=$lock/worker.norm

    _do_reexec=false
    if [ "$_was_boot" = true ]; then
        if [ "$_rc" = 0 ]; then
            last_boot_attempt_ts=0
            boot_check_attempts=0
        else
            last_boot_attempt_ts=$(date +%s)
        fi
    elif [ "$_was_mode" = gate ] && [ "$_plan_unsupported" = true ]; then
        legacy_update_all_enqueue "$_fin_ua_base" "$_fin_inc_self"
        last_id=$_fin_id
        last_action=$_fin_action
        last_ok=true
        last_err=''
        last_status='Updates queued.'
        set_result_simple "$_fin_id" true 'ok' '' '{}'
    elif [ "$_was_mode" = structured ] || [ "$_was_mode" = settings ] || { [ "$_was_mode" = gate ] && [ "$_legacy_marker" = false ]; }; then
        normalize_cli_result "$lock/worker.result" "$lock/worker.error" "$_rc" "$_norm"
        install_last_result "$_fin_id" "$_norm"
        _res_ok=$("$JQ" -r '.ok' "$_norm" 2>/dev/null)
        _res_msg=$("$JQ" -r '.message' "$_norm" 2>/dev/null)
        last_id=$_fin_id
        last_action=$_fin_action
        if [ "$_res_ok" = true ]; then
            last_ok=true
            last_err=''
            last_status='Ready.'
        else
            last_ok=false
            [ -n "$_res_msg" ] || _res_msg=${_err_text:-Action failed.}
            last_err=$_res_msg
            last_status=$_res_msg
        fi
        if [ "$_was_mode" = gate ] && [ "$_fin_action" = update_all ] &&
            [ "$last_ok" = true ] && [ "$_fin_inc_self" = true ]; then
            _self_avail=false
            _sua=$lock/self-available.$$.json
            if sh "$PKG" snapshot > "$_sua" 2>/dev/null &&
                "$JQ" -e '(.self_update.available // false) == true' "$_sua" >/dev/null 2>&1; then
                _self_avail=true
            fi
            rm -f "$_sua"
            if [ "$_self_avail" = true ]; then
                queue_append_unique "${_fin_ua_base}:self_update" 'self_update' '' '' || :
            fi
        fi
    else
        _legacy_structured=false
        if [ -s "$lock/worker.result" ] &&
            "$JQ" -se 'length == 1 and (.[0] | type) == "object" and
                (((.[0] | has("ok")) and ((.[0].ok | type) == "boolean")) or
                 ((.[0] | has("code")) and ((.[0].code | type) == "string")) or
                 ((.[0] | has("error_code")) and ((.[0].error_code | type) == "string")))' \
            "$lock/worker.result" >/dev/null 2>&1; then
            _legacy_structured=true
        fi
        if [ "$_legacy_structured" = true ]; then
            normalize_cli_result "$lock/worker.result" "$lock/worker.error" "$_rc" "$_norm"
            install_last_result "$_fin_id" "$_norm"
            _res_ok=$("$JQ" -r '.ok' "$_norm" 2>/dev/null)
            _res_msg=$("$JQ" -r '.message' "$_norm" 2>/dev/null)
            last_id=$_fin_id
            last_action=$_fin_action
            if [ "$_res_ok" = true ]; then
                last_ok=true
                last_err=''
                last_status='Ready.'
            else
                last_ok=false
                [ -n "$_res_msg" ] || _res_msg=${_err_text:-Action failed.}
                last_err=$_res_msg
                last_status=$_res_msg
            fi
        else
            last_id=$_fin_id
            last_action=$_fin_action
            if [ "$_rc" = 0 ]; then
                last_ok=true
                last_err=''
                last_status='Ready.'
                set_result_simple "$_fin_id" true 'ok' '' '{}'
            else
                last_ok=false
                last_err=${_err_text:-Action failed.}
                last_status=$last_err
                set_result_simple "$_fin_id" false 'error' "$last_err" '{}'
            fi
        fi
    fi
    if [ "$_was_boot" = false ] && [ "$last_ok" = true ] && [ "$_fin_action" = self_update ]; then
        _do_reexec=true
    fi

    if [ -f "$PEM_PIN_MARKER" ] && [ ! -L "$PEM_PIN_MARKER" ]; then
        _rw_pin=$(cat "$PEM_PIN_MARKER" 2>/dev/null || :)
        case $_rw_pin in
            "$ROOT/etc/keys/"*.pub)
                [ -f "$_rw_pin" ] && [ ! -L "$_rw_pin" ] && rm -f "$_rw_pin" || : ;;
        esac
        rm -f "$PEM_PIN_MARKER"
    fi
    if [ -f "$SETTINGS_BACKUP_META" ] && [ ! -L "$SETTINGS_BACKUP_META" ]; then
        _rw_cfg=$(sed -n '1p' "$SETTINGS_BACKUP_META" 2>/dev/null || :)
        _rw_prev=$(sed -n '2p' "$SETTINGS_BACKUP_META" 2>/dev/null || :)
        if [ -n "$_rw_cfg" ] && [ -n "$_rw_prev" ] && [ -f "$_rw_prev" ] && [ ! -L "$_rw_prev" ]; then
            cp -p "$_rw_prev" "$_rw_cfg.$$.tmp" 2>/dev/null && mv -f "$_rw_cfg.$$.tmp" "$_rw_cfg" 2>/dev/null || rm -f "$_rw_cfg.$$.tmp"
        fi
        rm -f "$SETTINGS_BACKUP_META" "$SETTINGS_BACKUP_FILE"
    fi
    rm -f "$lock/worker.result" "$lock/worker.error" "$lock/worker.rc" \
        "$lock/worker.legacy" "$lock/worker.plan-unsupported" "$_norm" \
        "$w_result.plan" "$w_err.plan" "$w_result.plan.norm" \
        "$PEM_REQUEST_FILE" "$PEM_PIN_MARKER.$$" "$PROGRESS_FILE" "$PROGRESS_FILE.$$"
    worker_pid=''
    worker_id=''
    worker_action=''
    worker_pkg=''
    worker_source_id=''
    worker_start_ts=''
    worker_is_boot_check=false
    worker_mode='legacy'
    worker_struct_action=''
    worker_gate_op=''
    worker_gate_pkg=''
    worker_gate_sid=''
    worker_ua_include_self=false
    worker_ua_base=''
    worker_pem_mode=''
    worker_pem_url=''
    worker_pem_token=''
    worker_settings_pkg=''
    worker_settings_has_values=false
    worker_settings_values='{}'
    worker_settings_key=''
    worker_settings_value='null'
    worker_settings_approve=false
    worker_settings_token=''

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

check_single_plan() {
    _csp_op=$1 _csp_pkg=$2 _csp_sid=$3
    _csp_out=$lock/plancheck.out
    _csp_err=$lock/plancheck.err
    _csp_norm=$lock/plancheck.norm
    _csp_res=$lock/plancheck.result
    rm -f "$_csp_out" "$_csp_err" "$_csp_norm" "$_csp_res"
    if [ -n "$_csp_sid" ]; then
        sh "$PKG" plan "$_csp_op" "$_csp_pkg" "$_csp_sid" >"$_csp_out" 2>"$_csp_err"
    else
        sh "$PKG" plan "$_csp_op" "$_csp_pkg" >"$_csp_out" 2>"$_csp_err"
    fi
    _csp_rc=$?
    if [ "$_csp_rc" != 0 ] && [ ! -s "$_csp_out" ] &&
        grep -qx 'Unknown command\.' "$_csp_err" 2>/dev/null; then
        PC_MODE=legacy
        PC_CODE=ok
        PC_MSG=''
        PC_RESULT=''
        rm -f "$_csp_out" "$_csp_err" "$_csp_norm" "$_csp_res"
        return 0
    fi
    normalize_cli_result "$_csp_out" "$_csp_err" "$_csp_rc" "$_csp_norm"
    _csp_ok=$("$JQ" -r '.ok' "$_csp_norm" 2>/dev/null)
    if [ "$_csp_ok" != true ]; then
        PC_MODE=deny
        PC_RESULT=$_csp_res
        cp "$_csp_norm" "$_csp_res"
        PC_CODE=$("$JQ" -r '.code' "$_csp_norm" 2>/dev/null)
        PC_MSG=$("$JQ" -r '.message' "$_csp_norm" 2>/dev/null)
        rm -f "$_csp_out" "$_csp_err" "$_csp_norm"
        return 0
    fi
    _csp_match=$("$JQ" -r --arg op "$_csp_op" --arg pkg "$_csp_pkg" --arg sid "$_csp_sid" '
        if (.data.steps | type) == "array" and ((.data.steps | length) == 1) then
            .data.steps[0] as $s |
            if ($s.action == $op) and ($s.pkg == $pkg) and (($sid == "") or ($s.source_id == $sid)) then "true" else "false" end
        else "false" end' "$_csp_norm" 2>/dev/null)
    if [ "$_csp_match" != true ]; then
        PC_MODE=deny
        PC_RESULT=$_csp_res
        "$JQ" -c '{ok:false,code:"confirmation_required",message:"Confirmation required for additional changes. Request and approve a plan first.",data:{steps:(.data.steps // []),requires_reboot:(.data.requires_reboot // false),warnings:(.data.warnings // [])}}' "$_csp_norm" > "$_csp_res"
        PC_CODE=confirmation_required
        PC_MSG='Confirmation required for additional changes. Request and approve a plan first.'
        rm -f "$_csp_out" "$_csp_err" "$_csp_norm"
        return 0
    fi
    PC_MODE=ok
    PC_CODE=ok
    PC_MSG=''
    PC_RESULT=''
    rm -f "$_csp_out" "$_csp_err" "$_csp_norm" "$_csp_res"
    return 0
}

ensure_file_writable "$RUN/req" && ensure_file_writable "$RUN/broken" &&
    ensure_file_writable "$RUN/launch-req" || exit 1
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
    if [ -n "$launch_pid" ]; then
        if ! reap_launch_worker; then
            _did_work=true
            idle_ticks=0
        fi
    fi
    retry_launch_releases
    prune_launch_leases
    handle_launch_request

    # 2. Check for incoming IPC request (always polled, even while worker is busy)
    if [ -s "$RUN/req" ]; then
        idle_ticks=0
        request=$lock/request
        dd if="$RUN/req" of="$request" bs=1 count=16385 2>/dev/null || exit 1
        _size=$(wc -c < "$request" | tr -d ' ')
        if [ "$_size" -gt 16384 ] 2>/dev/null; then
            bad_req_ticks=0
            ensure_req_file
            set_result_simple '' false invalid_input 'Request too large.' '{}'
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
            set_result_simple '' false invalid_input 'Malformed JSON request.' '{}'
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
            publish_ack_state "$id"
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
        operation=$("$JQ" -r '.operation | if type == "string" and (test("[\\r\\n\\x00]") | not) then . else "" end' "$request" 2>/dev/null)
        plan_pkg=$("$JQ" -r '(.pkg // .package) | if type == "string" and (test("[\\r\\n\\x00]") | not) then . else "" end' "$request" 2>/dev/null)
        preview_token=$("$JQ" -r '.preview_token | if type == "string" and (test("[\\r\\n\\x00]") | not) then . else "" end' "$request" 2>/dev/null)
        fingerprint=$("$JQ" -r '.fingerprint | if type == "string" and (test("[\\r\\n\\x00]") | not) then . else "" end' "$request" 2>/dev/null)
        plan_token=$("$JQ" -r '.plan_token | if type == "string" and (test("[\\r\\n\\x00]") | not) then . else "" end' "$request" 2>/dev/null)
        has_approval=$("$JQ" -r 'if has("preview_token") or has("fingerprint") then "true" else "false" end' "$request" 2>/dev/null)
        has_forbidden=$("$JQ" -r 'if has("steps") or has("path") or has("source_path") or has("plan_path") or has("step_list") then "true" else "false" end' "$request" 2>/dev/null)
        has_pem=$("$JQ" -r 'if has("pem") then "true" else "false" end' "$request" 2>/dev/null)
        trust_unsigned=$("$JQ" -r 'if has("trust_unsigned") then (if (.trust_unsigned | type) == "boolean" then (if .trust_unsigned then "true" else "false" end) else "invalid" end) else "absent" end' "$request" 2>/dev/null)
        approve_reset=$("$JQ" -r 'if has("approve_reset") then (if (.approve_reset | type) == "boolean" then (if .approve_reset then "true" else "false" end) else "invalid" end) else "absent" end' "$request" 2>/dev/null)
        has_confirmation_token=$("$JQ" -r 'if has("confirmation_token") then "true" else "false" end' "$request" 2>/dev/null)
        confirmation_token=$("$JQ" -r '.confirmation_token | if type == "string" and (test("[\\r\\n\\x00]") | not) then . else "" end' "$request" 2>/dev/null)
        plan_include_self=$("$JQ" -r 'if has("include_self") then (if (.include_self | type) == "boolean" then (if .include_self then "true" else "false" end) else "invalid" end) else "absent" end' "$request" 2>/dev/null)

        # Immediately ACK consumption of request
        if [ -n "$id" ]; then
            last_ack_id=$id
            record_recent_id "$id"
            publish_ack_state "$id"
        fi

        if [ "$has_forbidden" = true ]; then
            reject_request_now "$id" "$action" invalid_input 'Client-supplied paths and step lists are not accepted.' '{}'
            rm -f "$request"
            _did_work=true
            sleep 1
            continue
        fi
        if [ "$has_pem" = true ] && [ "$action" != source_preview ] && [ "$action" != source_add ]; then
            reject_request_now "$id" "$action" invalid_input 'pem is only supported for source_preview and source_add.' '{}'
            rm -f "$request"
            _did_work=true
            sleep 1
            continue
        fi
        if [ "$trust_unsigned" = invalid ]; then
            reject_request_now "$id" "$action" invalid_input 'Invalid trust_unsigned flag.' '{}'
            rm -f "$request"
            _did_work=true
            sleep 1
            continue
        fi
        if [ "$trust_unsigned" != absent ] && [ "$action" != source_add ]; then
            reject_request_now "$id" "$action" invalid_input 'trust_unsigned is only supported for source_add.' '{}'
            rm -f "$request"
            _did_work=true
            sleep 1
            continue
        fi
        if { [ "$approve_reset" != absent ] || [ "$has_confirmation_token" = true ]; } &&
            [ "$action" != set_config ] && [ "$action" != set-config ]; then
            reject_request_now "$id" "$action" invalid_input 'approve_reset and confirmation_token are only supported for set_config.' '{}'
            rm -f "$request"
            _did_work=true
            sleep 1
            continue
        fi
        if [ "$approve_reset" = invalid ]; then
            reject_request_now "$id" "$action" invalid_input 'Invalid approve_reset flag.' '{}'
            rm -f "$request"
            _did_work=true
            sleep 1
            continue
        fi
        if [ "$has_confirmation_token" = true ]; then
            if ! valid_token "$confirmation_token"; then
                reject_request_now "$id" "$action" invalid_input 'Missing or invalid confirmation_token.' '{}'
                rm -f "$request"
                _did_work=true
                sleep 1
                continue
            fi
            if [ "$approve_reset" != true ]; then
                reject_request_now "$id" "$action" invalid_input 'approve_reset must be true when confirmation_token is supplied.' '{}'
                rm -f "$request"
                _did_work=true
                sleep 1
                continue
            fi
        fi
        if [ "$plan_include_self" != absent ] && [ "$action" != plan ] && [ "$action" != update_all ]; then
            reject_request_now "$id" "$action" invalid_input 'include_self is only supported for update_all.' '{}'
            rm -f "$request"
            _did_work=true
            sleep 1
            continue
        fi
        # Package replacement and mirror copying are serialized. Launcher release
        # and heartbeat requests use their own channel and remain responsive.
        if [ -n "$launch_pid" ] && kill -0 "$launch_pid" 2>/dev/null; then
            reject_request_now "$id" "$action" busy 'An app launch is being prepared; try again shortly.' '{}'
            rm -f "$request"
            _did_work=true
            continue
        fi

        case $action in
            source_preview)
                if [ -z "$url" ]; then
                    reject_request_now "$id" "$action" invalid_input 'Missing or invalid url.' '{}'
                elif [ -n "$worker_pid" ]; then
                    reject_request_now "$id" "$action" busy 'Another operation is in progress.' '{}'
                else
                    _sp_pem=false
                    _sp_ready=true
                    if [ "$has_pem" = true ]; then
                        if prepare_pem_request "$request"; then
                            _sp_pem=true
                        else
                            _sp_ready=false
                            reject_request_now "$id" "$action" "${PEM_ERR_CODE:-invalid_input}" "${PEM_ERR_MSG:-Invalid pem field.}" '{}'
                        fi
                    fi
                    if [ "$_sp_ready" = true ]; then
                        if [ "$_sp_pem" = true ]; then
                            w_pem_mode=preview
                            w_pem_url=$url
                            w_pem_token=''
                        else
                            w_pem_mode=''
                            w_pem_url=''
                            w_pem_token=''
                        fi
                        start_structured_worker 'source_preview' "$id" "$action" '' '' false source-preview "$url"
                    fi
                fi
                rm -f "$request"
                _did_work=true ;;

            source_add)
                _sa_err=''
                if [ -z "$url" ]; then
                    _sa_err='Missing or invalid url.'
                elif [ "$trust_unsigned" = true ] && [ "$has_pem" = true ]; then
                    _sa_err='trust_unsigned cannot be combined with pem.'
                elif [ "$trust_unsigned" = true ]; then
                    if ! valid_token "$preview_token"; then
                        _sa_err='Missing or invalid preview_token.'
                    fi
                elif [ "$has_approval" = true ]; then
                    if ! valid_token "$preview_token"; then
                        _sa_err='Missing or invalid preview_token.'
                    elif ! valid_fingerprint "$fingerprint"; then
                        _sa_err='Missing or invalid fingerprint.'
                    fi
                fi
                if [ -n "$_sa_err" ]; then
                    reject_request_now "$id" "$action" invalid_input "$_sa_err" '{}'
                elif [ -n "$worker_pid" ]; then
                    reject_request_now "$id" "$action" busy 'Another operation is in progress.' '{}'
                else
                    _sa_pem=false
                    _sa_ready=true
                    if [ "$has_pem" = true ]; then
                        if prepare_pem_request "$request"; then
                            _sa_pem=true
                        else
                            _sa_ready=false
                            reject_request_now "$id" "$action" "${PEM_ERR_CODE:-invalid_input}" "${PEM_ERR_MSG:-Invalid pem field.}" '{}'
                        fi
                    fi
                    if [ "$_sa_ready" = true ] && [ "$_sa_pem" = true ] && [ "$has_approval" = true ]; then
                        _sa_pem_fp=$(pem_fingerprint_file "$PEM_REQUEST_FILE" req 2>/dev/null || :)
                        if [ -z "$_sa_pem_fp" ]; then
                            rm -f "$PEM_REQUEST_FILE"
                            _sa_ready=false
                            reject_request_now "$id" "$action" invalid_input 'Invalid PEM public key.' '{}'
                        elif [ "$_sa_pem_fp" != "$fingerprint" ]; then
                            rm -f "$PEM_REQUEST_FILE"
                            _sa_ready=false
                            reject_request_now "$id" "$action" fingerprint_mismatch 'Fingerprint does not match the supplied PEM public key.' '{}'
                        fi
                    fi
                    if [ "$_sa_ready" = true ]; then
                        if [ "$_sa_pem" = true ]; then
                            w_pem_mode=pin
                            w_pem_url=$url
                            if [ "$has_approval" = true ]; then
                                w_pem_token=$preview_token
                            else
                                w_pem_token=''
                            fi
                        else
                            w_pem_mode=''
                            w_pem_url=''
                            w_pem_token=''
                        fi
                        if [ "$trust_unsigned" = true ]; then
                            start_structured_worker 'source_add' "$id" "$action" '' '' false source-confirm "$url" "$preview_token" --trust-unsigned
                        elif [ "$has_approval" = true ]; then
                            start_structured_worker 'source_add' "$id" "$action" '' '' false source-confirm "$url" "$preview_token" "$fingerprint"
                        elif [ "$_sa_pem" = true ]; then
                            if [ -n "$name" ]; then
                                start_structured_worker 'source_add' "$id" "$action" '' '' false source-add "$url" "$name"
                            else
                                start_structured_worker 'source_add' "$id" "$action" '' '' false source-add "$url"
                            fi
                        else
                            if [ -n "$name" ]; then
                                start_worker "$id" "$action" '' '' false source-add "$url" "$name"
                            else
                                start_worker "$id" "$action" '' '' false source-add "$url"
                            fi
                        fi
                    fi
                fi
                rm -f "$request"
                _did_work=true ;;

            plan)
                _plan_err=''
                if ! valid_operation "$operation"; then
                    _plan_err='Invalid operation.'
                elif [ "$plan_include_self" = invalid ]; then
                    _plan_err='Invalid include_self flag.'
                elif [ "$operation" != update_all ] && [ "$plan_include_self" != absent ]; then
                    _plan_err='include_self is only supported for update_all.'
                elif [ "$operation" = update_all ]; then
                    if [ -n "$plan_pkg" ] || [ -n "$source_id" ]; then
                        _plan_err='update_all must omit pkg and source_id.'
                    fi
                else
                    if ! valid_id "$plan_pkg"; then
                        _plan_err='Invalid package ID.'
                    elif [ -n "$source_id" ] && ! valid_id "$source_id"; then
                        _plan_err='Invalid source ID.'
                    fi
                fi
                if [ -n "$_plan_err" ]; then
                    reject_request_now "$id" "$action" invalid_input "$_plan_err" '{}'
                elif [ -n "$worker_pid" ]; then
                    reject_request_now "$id" "$action" busy 'Another operation is in progress.' '{}'
                elif [ "$operation" = update_all ]; then
                    start_structured_worker 'plan' "$id" "$action" '' '' false plan update_all
                elif [ -n "$source_id" ]; then
                    start_structured_worker 'plan' "$id" "$action" "$plan_pkg" "$source_id" false plan "$operation" "$plan_pkg" "$source_id"
                else
                    start_structured_worker 'plan' "$id" "$action" "$plan_pkg" '' false plan "$operation" "$plan_pkg"
                fi
                rm -f "$request"
                _did_work=true ;;

            apply_plan)
                if ! valid_token "$plan_token"; then
                    reject_request_now "$id" "$action" invalid_input 'Missing or invalid plan_token.' '{}'
                elif [ -n "$worker_pid" ]; then
                    reject_request_now "$id" "$action" busy 'Another operation is in progress.' '{}'
                else
                    start_structured_worker 'apply_plan' "$id" "$action" '' '' false apply-plan "$plan_token"
                fi
                rm -f "$request"
                _did_work=true ;;

            enqueue)
                _qok=true
                _qerr=''
                _qcode='ok'
                _qresult_set=false
                case $job_action in
                    install|update|uninstall)
                        if ! valid_id "$pkg"; then
                            _qok=false
                            _qerr='Invalid package ID for enqueue.'
                            _qcode=invalid_input
                        elif [ -n "$source_id" ] && ! valid_id "$source_id"; then
                            _qok=false
                            _qerr='Invalid source ID for enqueue.'
                            _qcode=invalid_input
                        else
                            if [ -n "$worker_pid" ]; then
                                queue_append_unique "${id:-job-$(date +%s)}" "$job_action" "$pkg" "$source_id" || {
                                    _qok=false
                                    _qerr='Failed to update queue.'
                                    _qcode=error
                                }
                            else
                                check_single_plan "$job_action" "$pkg" "$source_id"
                                if [ "$PC_MODE" = legacy ] || [ "$PC_MODE" = ok ]; then
                                    queue_append_unique "${id:-job-$(date +%s)}" "$job_action" "$pkg" "$source_id" || {
                                        _qok=false
                                        _qerr='Failed to update queue.'
                                        _qcode=error
                                    }
                                else
                                    _qok=false
                                    _qerr=$PC_MSG
                                    _qcode=$PC_CODE
                                    install_last_result "$id" "$PC_RESULT"
                                    rm -f "$PC_RESULT"
                                    _qresult_set=true
                                fi
                            fi
                        fi ;;
                    self_update)
                        queue_append_unique "${id:-job-$(date +%s)}" 'self_update' '' '' || {
                            _qok=false
                            _qerr='Failed to update queue.'
                            _qcode=error
                        } ;;
                    *)
                        _qok=false
                        _qerr='Invalid job_action for enqueue.'
                        _qcode=invalid_input ;;
                esac
                last_id=$id
                last_action=$action
                last_ok=$_qok
                last_err=$_qerr
                if [ "$_qresult_set" = false ]; then
                    if [ "$_qok" = true ]; then
                        set_result_simple "$id" true 'ok' '' '{}'
                    else
                        set_result_simple "$id" false "$_qcode" "$_qerr" '{}'
                    fi
                fi
                [ -z "$worker_pid" ] && last_status=${_qerr:-Ready.}
                publish_state "$last_status" "$last_id" "$last_action" "$last_ok" "$last_err"
                rm -f "$request"
                _did_work=true ;;

            update_all)
                _inc_self=$("$JQ" -r 'if has("include_self") then (if (.include_self | type) == "boolean" then (if .include_self then "true" else "false" end) else "invalid" end) else "true" end' "$request" 2>/dev/null)
                if [ "$_inc_self" = invalid ]; then
                    reject_request_now "$id" "$action" invalid_input 'Invalid include_self flag.' '{}'
                elif [ -n "$worker_pid" ]; then
                    _ua_base=${id:-ua-$(date +%s)}
                    : > "$PROMPT_DISMISSED_MARKER"
                    if queue_append_unique "${_ua_base}:update_all" 'update_all' '' '' "$_inc_self"; then
                        set_result_simple "$id" true 'ok' '' '{}'
                        last_id=$id; last_action=$action; last_ok=true; last_err=''
                        last_status='Updates queued.'
                    else
                        reject_request_now "$id" "$action" error 'Failed to update queue.' '{}'
                    fi
                else
                    _ua_base=${id:-ua-$(date +%s)}
                    : > "$PROMPT_DISMISSED_MARKER"
                    start_gate_worker "$id" "$action" '' '' update_all '' '' "$_inc_self" "$_ua_base"
                fi
                rm -f "$request"
                _did_work=true ;;

            queue_cancel)
                if queue_cancel "$job_id" "$pkg"; then
                    set_result_simple "$id" true 'ok' '' '{}'
                    last_id=$id; last_action=$action; last_ok=true; last_err=''
                    [ -z "$worker_pid" ] && last_status='Queue updated.'
                else
                    set_result_simple "$id" false 'error' 'Failed to cancel queued job.' '{}'
                    last_id=$id; last_action=$action; last_ok=false; last_err='Failed to cancel queued job.'
                fi
                publish_state "$last_status" "$last_id" "$last_action" "$last_ok" "$last_err"
                rm -f "$request"
                _did_work=true ;;

            dismiss_update_prompt)
                : > "$PROMPT_DISMISSED_MARKER"
                set_result_simple "$id" true 'ok' '' '{}'
                last_id=$id; last_action=$action; last_ok=true; last_err=''
                [ -z "$worker_pid" ] && last_status='Ready.'
                publish_state "$last_status" "$last_id" "$last_action" "$last_ok" "$last_err"
                rm -f "$request"
                _did_work=true ;;

            prompt_answer)
                _pa_pid=$("$JQ" -r '.prompt_id | if type == "string" and (test("[\\r\\n\\x00]") | not) then . else "" end' "$request" 2>/dev/null)
                _pa_cancelled=$("$JQ" -r 'if has("cancelled") then (if (.cancelled | type) == "boolean" then (if .cancelled then "true" else "false" end) else "invalid" end) else "false" end' "$request" 2>/dev/null)
                _pa_val=$("$JQ" -r 'if has("value") then (if (.value | type) == "string" then (if (.value | test("\\x00")) then "" else .value end) elif (.value | type) == "boolean" then (if .value then "yes" else "no" end) else "" end) else "" end' "$request" 2>/dev/null)
                _pa_bad_val=$("$JQ" -r 'if has("value") and ((.value | type) != "string") and ((.value | type) != "boolean") and (.value != null) then "true" elif ((.value | type) == "string") and (.value | test("\\x00")) then "true" else "false" end' "$request" 2>/dev/null)
                if ! valid_prompt_id "$_pa_pid"; then
                    reject_request_now "$id" "$action" invalid_input 'Missing or invalid prompt_id.' '{}'
                elif [ "$_pa_cancelled" = invalid ] || [ "$_pa_bad_val" = true ]; then
                    reject_request_now "$id" "$action" invalid_input 'Invalid prompt_answer payload.' '{}'
                elif [ ! -f "$PROMPT_FILE" ] || [ -L "$PROMPT_FILE" ]; then
                    reject_request_now "$id" "$action" stale_prompt 'No active prompt.' '{}'
                else
                    _pa_cur_id=$("$JQ" -r 'if type == "object" and (.id | type) == "string" then .id else "" end' "$PROMPT_FILE" 2>/dev/null || printf '')
                    _pa_cur_type=$("$JQ" -r 'if type == "object" and (.type | type) == "string" then .type else "" end' "$PROMPT_FILE" 2>/dev/null || printf '')
                    if [ "$_pa_cur_id" != "$_pa_pid" ]; then
                        reject_request_now "$id" "$action" stale_prompt 'Prompt is no longer active.' '{}'
                    elif [ "$_pa_cancelled" = false ] && [ "$_pa_cur_type" = confirm ] && [ "$_pa_val" != yes ] && [ "$_pa_val" != no ]; then
                        reject_request_now "$id" "$action" invalid_input 'Invalid confirm response value (expected yes or no).' '{}'
                    elif [ "$_pa_cancelled" = false ] && [ "$_pa_cur_type" = choose ] && ! "$JQ" -e --arg v "$_pa_val" '(.options | type) == "array" and (.options | index($v) != null)' "$PROMPT_FILE" >/dev/null 2>&1; then
                        reject_request_now "$id" "$action" invalid_input 'Selected option is not valid for this prompt.' '{}'
                    elif [ -L "$PROMPT_RESPONSE_FILE" ]; then
                        reject_request_now "$id" "$action" invalid_input 'Unsafe prompt response symlink.' '{}'
                    elif "$JQ" -cn --arg id "$_pa_pid" --arg value "$_pa_val" --argjson cancelled "$_pa_cancelled" \
                        '{id:$id,value:$value,cancelled:$cancelled}' > "$PROMPT_RESPONSE_FILE.$$" 2>/dev/null &&
                        chmod 644 "$PROMPT_RESPONSE_FILE.$$" 2>/dev/null &&
                        mv -f "$PROMPT_RESPONSE_FILE.$$" "$PROMPT_RESPONSE_FILE" 2>/dev/null; then
                        rm -f "$PROMPT_FILE" 2>/dev/null || :
                        set_result_simple "$id" true 'ok' '' '{}'
                        last_id=$id; last_action=$action; last_ok=true; last_err=''
                        [ -z "$worker_pid" ] && last_status='Ready.'
                        publish_state "$last_status" "$last_id" "$last_action" "$last_ok" "$last_err"
                    else
                        rm -f "$PROMPT_RESPONSE_FILE.$$" 2>/dev/null || :
                        reject_request_now "$id" "$action" error 'Failed to write prompt response.' '{}'
                    fi
                fi
                rm -f "$request"
                _did_work=true ;;

            fetch_media)
                if ! "$JQ" -e '
                    def valid_https: type == "string" and test("\\Ahttps://[^/?#]") and (test("[[:space:][:cntrl:]]") | not);
                    (.urls | type == "array") and ((.urls | length) >= 1) and ((.urls | length) <= 4) and (.urls | all(valid_https))
                ' "$request" >/dev/null 2>&1; then
                    set_result_simple "$id" false invalid_input 'Invalid media URLs (1-4 HTTPS URLs required).' '{}'
                    last_id=$id; last_action=$action; last_ok=false; last_err='Invalid media URLs (1-4 HTTPS URLs required).'
                    publish_state "$last_status" "$last_id" "$last_action" "$last_ok" "$last_err"
                elif [ -n "$media_pid" ] && kill -0 "$media_pid" 2>/dev/null; then
                    # Coalesce latest validated request so background icon fetches never trigger error banners.
                    "$JQ" -r '.urls[]' "$request" > "$lock/media-pending" 2>/dev/null || :
                    set_result_simple "$id" true 'ok' '' '{}'
                    last_id=$id; last_action=$action; last_ok=true; last_err=''
                    publish_state "$last_status" "$last_id" "$last_action" "$last_ok" "$last_err"
                else
                    _m_u1=$("$JQ" -r '.urls[0] // empty' "$request")
                    _m_u2=$("$JQ" -r '.urls[1] // empty' "$request")
                    _m_u3=$("$JQ" -r '.urls[2] // empty' "$request")
                    _m_u4=$("$JQ" -r '.urls[3] // empty' "$request")
                    if start_media_worker "$_m_u1" "$_m_u2" "$_m_u3" "$_m_u4"; then
                        set_result_simple "$id" true 'ok' '' '{}'
                        last_id=$id; last_action=$action; last_ok=true; last_err=''
                    else
                        set_result_simple "$id" false 'error' 'Cannot acquire media lock.' '{}'
                        last_id=$id; last_action=$action; last_ok=false; last_err='Cannot acquire media lock.'
                    fi
                    publish_state "$last_status" "$last_id" "$last_action" "$last_ok" "$last_err"
                fi
                rm -f "$request"
                _did_work=true ;;

            clear_media)
                if sh "$PKG" clear-media >/dev/null 2>&1; then
                    set_result_simple "$id" true 'ok' '' '{}'
                    last_id=$id; last_action=$action; last_ok=true; last_err=''
                    [ -z "$worker_pid" ] && last_status='Media cache cleared.'
                else
                    set_result_simple "$id" false 'error' 'Failed to clear media cache.' '{}'
                    last_id=$id; last_action=$action; last_ok=false; last_err='Failed to clear media cache.'
                fi
                publish_state "$last_status" "$last_id" "$last_action" "$last_ok" "$last_err"
                rm -f "$request"
                _did_work=true ;;

            *)
                # Direct serialized worker actions (backward compatible)
                if [ -n "$worker_pid" ]; then
                    set_result_simple "$id" false busy 'Another operation is in progress.' '{}'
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
                        fetch_directory|fetch-directory)
                            start_worker "$id" "$action" '' '' false fetch-directory ;;
                        install)
                            if ! valid_id "$pkg"; then
                                reject_request_now "$id" "$action" invalid_input 'Invalid package ID.' '{}'
                            elif [ -n "$source_id" ] && ! valid_id "$source_id"; then
                                reject_request_now "$id" "$action" invalid_input 'Invalid source ID.' '{}'
                            else
                                start_gate_worker "$id" "$action" "$pkg" "$source_id" install "$pkg" "$source_id"
                            fi ;;
                        update)
                            if ! valid_id "$pkg"; then
                                reject_request_now "$id" "$action" invalid_input 'Invalid package ID.' '{}'
                            elif [ -n "$source_id" ] && ! valid_id "$source_id"; then
                                reject_request_now "$id" "$action" invalid_input 'Invalid source ID.' '{}'
                            else
                                start_gate_worker "$id" "$action" "$pkg" "$source_id" update "$pkg" "$source_id"
                            fi ;;
                        uninstall|enable|disable)
                            if ! valid_id "$pkg"; then
                                reject_request_now "$id" "$action" invalid_input 'Invalid package ID.' '{}'
                            elif [ -n "$source_id" ] && ! valid_id "$source_id"; then
                                reject_request_now "$id" "$action" invalid_input 'Invalid source ID.' '{}'
                            else
                                start_gate_worker "$id" "$action" "$pkg" '' "$action" "$pkg" ''
                            fi ;;
                        source_remove|source_enable|source_disable)
                            start_worker "$id" "$action" '' "$source_id" false "source-${action#source_}" "$source_id" ;;
                        apply|get-config)
                            start_worker "$id" "$action" "$pkg" '' false "$action" "$pkg" ;;
                        set_config|set-config)
                            if [ "$has_values" != true ] && [ -z "$key" ]; then
                                reject_request_now "$id" "$action" invalid_input 'Missing values object or key.' '{}'
                            else
                                _settings_approve=false
                                if [ "$approve_reset" = true ]; then
                                    _settings_approve=true
                                fi
                                start_settings_worker "$id" "$action" "$pkg" "$has_values" "$values_json" "$key" "$value_json" "$_settings_approve" "$confirmation_token"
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
                            reject_request_now "$id" "$action" invalid_input 'Unknown or malformed request.' '{}' ;;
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
            _q_inc=$("$JQ" -r 'if .include_self == false then "false" else "true" end' "$_head" 2>/dev/null)
            rm -f "$_head"
            case $_q_act in
                install)
                    start_gate_worker "$_q_id" 'install' "$_q_pkg" "$_q_sid" install "$_q_pkg" "$_q_sid" ;;
                update)
                    start_gate_worker "$_q_id" 'update' "$_q_pkg" "$_q_sid" update "$_q_pkg" "$_q_sid" ;;
                uninstall)
                    start_gate_worker "$_q_id" 'uninstall' "$_q_pkg" '' uninstall "$_q_pkg" '' ;;
                update_all)
                    start_gate_worker "$_q_id" 'update_all' '' '' update_all '' '' "$_q_inc" "$_q_id" ;;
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
