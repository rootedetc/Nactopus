#!/bin/sh
# Nactopus interactive prompt helper for package hooks, scripts, and apps.
# Writes a prompt request to $RUN/prompt.json and waits atomically for
# $RUN/prompt-response.json written by nactopusd.sh (prompt_answer IPC).
# Compatible with POSIX /bin/sh (BusyBox 1.21.1) and jq >= 1.5 (optional).
set -f
umask 077

ROOT=${NACTOPUS_ROOT:-/opt/nactopus}
RUN=${NACTOPUS_RUN:-/tmp/nactopus}
PROMPT_FILE=$RUN/prompt.json
RESP_FILE=$RUN/prompt-response.json

# Locate an executable on PATH without the command builtin (missing in BusyBox 1.21.1 ash).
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
            if [ "$_fc_ifs_set" = x ]; then IFS=$_fc_old_ifs; else unset IFS; fi
            if [ "$_fc_noglob" -eq 0 ]; then set +f; fi
            printf '%s\n' "$_fc_dir/$1"
            return 0
        fi
    done
    if [ "$_fc_ifs_set" = x ]; then IFS=$_fc_old_ifs; else unset IFS; fi
    if [ "$_fc_noglob" -eq 0 ]; then set +f; fi
    return 1
}

JQ=${NACTOPUS_JQ:-$ROOT/bin/jq}
if [ ! -x "$JQ" ]; then
    JQ=$(find_cmd jq 2>/dev/null || :)
fi

usage() {
    cat >&2 <<'EOF'
Usage:
  nactopus-prompt.sh confirm "Title" "Message" [--yes "Yes"] [--no "No"] [--default yes|no] [--timeout N] [--id ID]
  nactopus-prompt.sh choose "Title" "Message" "opt1" "opt2" ... [--default VAL] [--timeout N] [--id ID]
  nactopus-prompt.sh notice "Title" "Message" [--ok "OK"] [--timeout N] [--id ID]

Exit codes:
  confirm: 0=yes, 1=no, 2=cancel/timeout/error
  choose:  0=ok (selected value on stdout), 2=cancel/timeout/error
  notice:  0=ok, 2=cancel/timeout/error
EOF
    exit 2
}

json_escape() {
    if [ -n "$JQ" ] && [ -x "$JQ" ]; then
        printf '%s' "$1" | "$JQ" -Rs '.'
        return 0
    fi
    # Fallback pure-POSIX JSON string encoder.
    _je_esc=$(printf '%s' "$1" | awk '
        BEGIN { ORS="" }
        {
            if (NR > 1) print "\\n"
            s = $0
            gsub(/\\/, "\\\\", s)
            gsub(/"/, "\\\"", s)
            gsub(/\r/, "\\r", s)
            gsub(/\t/, "\\t", s)
            print s
        }
    ')
    printf '"%s"' "$_je_esc"
}

valid_timeout() {
    case $1 in
        ''|*[!0-9]*) return 1 ;;
    esac
    [ "$1" -ge 1 ] 2>/dev/null && [ "$1" -le 300 ] 2>/dev/null
}

valid_prompt_id() {
    [ -n "$1" ] && [ "${#1}" -le 64 ] || return 1
    case $1 in
        *[!A-Za-z0-9_-]*) return 1 ;;
    esac
    return 0
}

make_prompt_id() {
    _mp_now=$(date +%s 2>/dev/null || printf '0')
    _mp_id="prompt-${_mp_now}-$$"
    valid_prompt_id "$_mp_id" || _mp_id="prompt-$$"
    printf '%s' "$_mp_id"
}

# Check NACTOPUS_ANSWERS JSON object for a non-interactive answer.
# Checks keys in priority order: prompt_id, "$NACTOPUS_PKG_ID:$title", "$title", "default".
# Prints found value as string on stdout and returns 0, or returns 1 if absent.
lookup_noninteractive_answer() {
    _lna_id=$1 _lna_title=$2
    [ -n "${NACTOPUS_ANSWERS:-}" ] || return 1
    [ -n "$JQ" ] && [ -x "$JQ" ] || return 1
    _lna_pkg=${NACTOPUS_PKG_ID:-${NACTOPUS_JOB_PACKAGE:-}}
    _lna_out=$(printf '%s' "$NACTOPUS_ANSWERS" | "$JQ" -r \
        --arg id "$_lna_id" \
        --arg ptitle "${_lna_pkg:+$_lna_pkg:}$_lna_title" \
        --arg title "$_lna_title" '
        if type != "object" then error("not_object")
        elif ($id != "" and has($id)) then .[$id]
        elif ($ptitle != "" and has($ptitle)) then .[$ptitle]
        elif ($title != "" and has($title)) then .[$title]
        elif has("default") then .default
        else error("missing")
        end |
        if type == "boolean" then (if . then "yes" else "no" end)
        elif type == "string" then .
        elif type == "number" then tostring
        else error("bad_type")
        end
    ' 2>/dev/null) || return 1
    printf '%s' "$_lna_out"
    return 0
}

option_in_file() {
    _oif_val=$1 _oif_file=$2
    [ -f "$_oif_file" ] || return 1
    _oif_needle=$(printf '%s' "$_oif_val" | awk 'BEGIN{ORS=""}{if(NR>1)print "\x1e"; print $0}')
    while IFS= read -r _oif_line || [ -n "$_oif_line" ]; do
        [ "$_oif_line" = "$_oif_needle" ] && return 0
    done < "$_oif_file"
    return 1
}

# Store options safely (one JSON-encoded string per line + one \x1e-escaped raw line per line).
OPTS_JSON_FILE=''
OPTS_RAW_FILE=''
PROMPT_ID=''
CLEANUP_ACTIVE=0

prompt_file_matches_id() {
    _pfm_file=$1 _pfm_id=$2
    [ -f "$_pfm_file" ] && [ ! -L "$_pfm_file" ] || return 1
    if [ -n "$JQ" ] && [ -x "$JQ" ]; then
        _pfm_cur=$("$JQ" -r '.id // ""' "$_pfm_file" 2>/dev/null || printf '')
        [ "$_pfm_cur" = "$_pfm_id" ]
        return $?
    fi
    grep -F "\"id\":\"$_pfm_id\"" "$_pfm_file" >/dev/null 2>&1
}

cleanup() {
    if [ "$CLEANUP_ACTIVE" = 1 ] && [ -n "$PROMPT_ID" ]; then
        if prompt_file_matches_id "$PROMPT_FILE" "$PROMPT_ID"; then
            rm -f "$PROMPT_FILE"
        fi
        if prompt_file_matches_id "$RESP_FILE" "$PROMPT_ID"; then
            rm -f "$RESP_FILE"
        fi
    fi
    rm -f "$PROMPT_FILE.$$" "$RESP_FILE.$$"
    [ -z "$OPTS_JSON_FILE" ] || rm -f "$OPTS_JSON_FILE"
    [ -z "$OPTS_RAW_FILE" ] || rm -f "$OPTS_RAW_FILE"
}
trap cleanup EXIT
trap 'exit 2' HUP INT TERM

[ $# -ge 3 ] || usage
CMD=$1
TITLE=$2
MESSAGE=$3
shift 3

case $CMD in
    confirm|choose|notice) ;;
    *) usage ;;
esac

YES_LABEL='Yes'
NO_LABEL='No'
OK_LABEL='OK'
DEFAULT_VAL=''
HAS_DEFAULT=0
TIMEOUT=60
CUSTOM_ID=''

if [ "$CMD" = choose ]; then
    OPTS_JSON_FILE="$RUN/.prompt-opts-json.$$"
    OPTS_RAW_FILE="$RUN/.prompt-opts-raw.$$"
    [ ! -L "$RUN" ] || exit 2
    mkdir -p "$RUN" 2>/dev/null || exit 2
    : > "$OPTS_JSON_FILE" || exit 2
    : > "$OPTS_RAW_FILE" || exit 2
fi
OPT_COUNT=0

while [ $# -gt 0 ]; do
    case $1 in
        --yes)
            [ "$CMD" = confirm ] && [ $# -ge 2 ] || usage
            YES_LABEL=$2
            shift 2 ;;
        --no)
            [ "$CMD" = confirm ] && [ $# -ge 2 ] || usage
            NO_LABEL=$2
            shift 2 ;;
        --ok)
            [ "$CMD" = notice ] && [ $# -ge 2 ] || usage
            OK_LABEL=$2
            shift 2 ;;
        --default)
            [ $# -ge 2 ] || usage
            DEFAULT_VAL=$2
            HAS_DEFAULT=1
            shift 2 ;;
        --timeout)
            [ $# -ge 2 ] || usage
            TIMEOUT=$2
            shift 2 ;;
        --id)
            [ $# -ge 2 ] || usage
            CUSTOM_ID=$2
            shift 2 ;;
        --)
            shift
            if [ "$CMD" = choose ]; then
                while [ $# -gt 0 ]; do
                    json_escape "$1" >> "$OPTS_JSON_FILE" || exit 2
                    printf '\n' >> "$OPTS_JSON_FILE" || exit 2
                    printf '%s' "$1" | awk 'BEGIN{ORS=""}{if(NR>1)print "\x1e"; print $0}' >> "$OPTS_RAW_FILE" || exit 2
                    printf '\n' >> "$OPTS_RAW_FILE" || exit 2
                    OPT_COUNT=$((OPT_COUNT + 1))
                    shift
                done
            else
                [ $# -eq 0 ] || usage
            fi ;;
        --*)
            usage ;;
        *)
            if [ "$CMD" = choose ]; then
                json_escape "$1" >> "$OPTS_JSON_FILE" || exit 2
                printf '\n' >> "$OPTS_JSON_FILE" || exit 2
                printf '%s' "$1" | awk 'BEGIN{ORS=""}{if(NR>1)print "\x1e"; print $0}' >> "$OPTS_RAW_FILE" || exit 2
                printf '\n' >> "$OPTS_RAW_FILE" || exit 2
                OPT_COUNT=$((OPT_COUNT + 1))
                shift
            else
                usage
            fi ;;
    esac
done

if ! valid_timeout "$TIMEOUT"; then
    printf 'Invalid timeout: %s (expected 1..300).\n' "$TIMEOUT" >&2
    exit 2
fi

if [ -n "$CUSTOM_ID" ]; then
    valid_prompt_id "$CUSTOM_ID" || { printf 'Invalid prompt id.\n' >&2; exit 2; }
    PROMPT_ID=$CUSTOM_ID
else
    PROMPT_ID=$(make_prompt_id)
fi

if [ "$CMD" = choose ] && [ "$OPT_COUNT" -lt 1 ]; then
    printf 'choose requires at least one option.\n' >&2
    exit 2
fi

if [ "$CMD" = confirm ] && [ "$HAS_DEFAULT" = 1 ]; then
    case $DEFAULT_VAL in
        yes|no) ;;
        *) printf 'Invalid confirm --default: %s (expected yes or no).\n' "$DEFAULT_VAL" >&2; exit 2 ;;
    esac
fi

if [ "$CMD" = choose ] && [ "$HAS_DEFAULT" = 1 ]; then
    if ! option_in_file "$DEFAULT_VAL" "$OPTS_RAW_FILE"; then
        printf 'Invalid choose --default: not in options.\n' >&2
        exit 2
    fi
fi

# Non-interactive fallback: check NACTOPUS_ANSWERS JSON, then --default, else exit 2 immediately.
if [ "${NACTOPUS_NONINTERACTIVE:-0}" = 1 ]; then
    _ni_val=''
    _ni_found=0
    if _ni_val=$(lookup_noninteractive_answer "$PROMPT_ID" "$TITLE"); then
        _ni_found=1
    elif [ "$HAS_DEFAULT" = 1 ]; then
        _ni_val=$DEFAULT_VAL
        _ni_found=1
    fi
    if [ "$_ni_found" != 1 ]; then
        exit 2
    fi
    case $CMD in
        confirm)
            case $_ni_val in
                yes|YES|Yes|true) exit 0 ;;
                no|NO|No|false) exit 1 ;;
                *) exit 2 ;;
            esac ;;
        choose)
            if option_in_file "$_ni_val" "$OPTS_RAW_FILE"; then
                printf '%s\n' "$_ni_val"
                exit 0
            fi
            exit 2 ;;
        notice)
            exit 0 ;;
    esac
fi

for _chk in "$RUN" "$PROMPT_FILE" "$RESP_FILE"; do
    [ ! -L "$_chk" ] || { printf 'Unsafe prompt symlink: %s\n' "$_chk" >&2; exit 2; }
done
mkdir -p "$RUN" 2>/dev/null || { printf 'Cannot create runtime directory: %s\n' "$RUN" >&2; exit 2; }

# Build options JSON array.
OPTS_JSON='[]'
if [ "$CMD" = choose ] && [ -s "$OPTS_JSON_FILE" ]; then
    if [ -n "$JQ" ] && [ -x "$JQ" ]; then
        OPTS_JSON=$("$JQ" -cs '.' "$OPTS_JSON_FILE" 2>/dev/null || printf '[]')
    else
        _oj_acc=''
        while IFS= read -r _oj_line || [ -n "$_oj_line" ]; do
            [ -n "$_oj_line" ] || continue
            if [ -n "$_oj_acc" ]; then
                _oj_acc="$_oj_acc,$_oj_line"
            else
                _oj_acc="$_oj_line"
            fi
        done < "$OPTS_JSON_FILE"
        OPTS_JSON="[$_oj_acc]"
    fi
fi

CREATED_AT=$(date +%s 2>/dev/null || printf '0')
case $CREATED_AT in ''|*[!0-9]*) CREATED_AT=0 ;; esac

# Remove any stale response for a previous prompt before publishing ours.
if [ -e "$RESP_FILE" ] && [ ! -L "$RESP_FILE" ]; then
    rm -f "$RESP_FILE" 2>/dev/null || :
fi

if [ -n "$JQ" ] && [ -x "$JQ" ]; then
    "$JQ" -cn \
        --arg id "$PROMPT_ID" \
        --arg type "$CMD" \
        --arg title "$TITLE" \
        --arg message "$MESSAGE" \
        --arg yesLabel "$YES_LABEL" \
        --arg noLabel "$NO_LABEL" \
        --arg okLabel "$OK_LABEL" \
        --argjson options "$OPTS_JSON" \
        --arg default "$DEFAULT_VAL" \
        --argjson timeout "$TIMEOUT" \
        --argjson created_at "$CREATED_AT" \
        '{id:$id,type:$type,title:$title,message:$message,yesLabel:$yesLabel,noLabel:$noLabel,okLabel:$okLabel,options:$options,default:$default,timeout:$timeout,created_at:$created_at}' \
        > "$PROMPT_FILE.$$" 2>/dev/null || exit 2
else
    _j_id=$(json_escape "$PROMPT_ID")
    _j_type=$(json_escape "$CMD")
    _j_title=$(json_escape "$TITLE")
    _j_msg=$(json_escape "$MESSAGE")
    _j_yes=$(json_escape "$YES_LABEL")
    _j_no=$(json_escape "$NO_LABEL")
    _j_ok=$(json_escape "$OK_LABEL")
    _j_def=$(json_escape "$DEFAULT_VAL")
    printf '{"id":%s,"type":%s,"title":%s,"message":%s,"yesLabel":%s,"noLabel":%s,"okLabel":%s,"options":%s,"default":%s,"timeout":%s,"created_at":%s}\n' \
        "$_j_id" "$_j_type" "$_j_title" "$_j_msg" "$_j_yes" "$_j_no" "$_j_ok" "$OPTS_JSON" "$_j_def" "$TIMEOUT" "$CREATED_AT" \
        > "$PROMPT_FILE.$$" 2>/dev/null || exit 2
fi

CLEANUP_ACTIVE=1
chmod 644 "$PROMPT_FILE.$$" 2>/dev/null || :
mv -f "$PROMPT_FILE.$$" "$PROMPT_FILE" 2>/dev/null || exit 2

_start_ts=$(date +%s 2>/dev/null || printf '0')
case $_start_ts in ''|*[!0-9]*) _start_ts=0 ;; esac
_ticks=0

while :; do
    if [ -f "$RESP_FILE" ] && [ ! -L "$RESP_FILE" ]; then
        if [ -n "$JQ" ] && [ -x "$JQ" ]; then
            _r_id=$("$JQ" -r 'if type == "object" and (.id | type) == "string" then .id else "" end' "$RESP_FILE" 2>/dev/null || printf '')
            if [ "$_r_id" = "$PROMPT_ID" ]; then
                _r_cancel=$("$JQ" -r 'if .cancelled == true then "true" else "false" end' "$RESP_FILE" 2>/dev/null || printf 'true')
                _r_val=$("$JQ" -r 'if (.value | type) == "string" then .value elif (.value | type) == "boolean" then (if .value then "yes" else "no" end) else "" end' "$RESP_FILE" 2>/dev/null || printf '')
                if [ "$_r_cancel" = true ]; then
                    exit 2
                fi
                case $CMD in
                    confirm)
                        case $_r_val in
                            yes) exit 0 ;;
                            no) exit 1 ;;
                            *) exit 2 ;;
                        esac ;;
                    choose)
                        if option_in_file "$_r_val" "$OPTS_RAW_FILE"; then
                            printf '%s\n' "$_r_val"
                            exit 0
                        fi
                        exit 2 ;;
                    notice)
                        exit 0 ;;
                esac
            fi
        else
            # Minimal fallback parser when jq is unavailable.
            if grep -F "\"id\":\"$PROMPT_ID\"" "$RESP_FILE" >/dev/null 2>&1; then
                if grep -F '"cancelled":true' "$RESP_FILE" >/dev/null 2>&1; then
                    exit 2
                fi
                _r_val=$(sed -n 's/.*"value":"\([^"]*\)".*/\1/p' "$RESP_FILE" | head -n 1)
                case $CMD in
                    confirm)
                        case $_r_val in
                            yes) exit 0 ;;
                            no) exit 1 ;;
                            *) exit 2 ;;
                        esac ;;
                    choose)
                        if option_in_file "$_r_val" "$OPTS_RAW_FILE"; then
                            printf '%s\n' "$_r_val"
                            exit 0
                        fi
                        exit 2 ;;
                    notice)
                        exit 0 ;;
                esac
            fi
        fi
    fi

    _now_ts=$(date +%s 2>/dev/null || printf '0')
    case $_now_ts in ''|*[!0-9]*) _now_ts=0 ;; esac
    _elapsed=$((_now_ts - _start_ts))
    if [ "$_elapsed" -lt 0 ] 2>/dev/null; then
        _elapsed=$_ticks
    fi
    if [ "$_elapsed" -ge "$TIMEOUT" ] 2>/dev/null || [ "$_ticks" -ge "$TIMEOUT" ] 2>/dev/null; then
        exit 2
    fi
    sleep 1
    _ticks=$((_ticks + 1))
done
