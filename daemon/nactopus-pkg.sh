#!/bin/sh
# Nactopus package engine. stdout is JSON; diagnostics go to stderr.
# Compatible with POSIX /bin/sh (BusyBox 1.21.1) and jq >= 1.5.
umask 077
LC_ALL=C
export LC_ALL

ROOT=${NACTOPUS_ROOT:-/opt/nactopus}
RUN=${NACTOPUS_RUN:-/tmp/nactopus}
SELF_SCRIPT=$0
case $SELF_SCRIPT in
    /*) ;;
    *) SELF_SCRIPT=$(CDPATH= cd -- "$(dirname -- "$SELF_SCRIPT")" && pwd)/${SELF_SCRIPT##*/} ;;
esac
SCRIPT_DIR=${SELF_SCRIPT%/*}
[ -n "$SCRIPT_DIR" ] || SCRIPT_DIR=.
RESOLVE_JQ=${NACTOPUS_RESOLVE_JQ:-}
if [ -z "$RESOLVE_JQ" ]; then
    if [ -r "$ROOT/daemon/resolve.jq" ]; then RESOLVE_JQ=$ROOT/daemon/resolve.jq
    elif [ -r "$SCRIPT_DIR/resolve.jq" ]; then RESOLVE_JQ=$SCRIPT_DIR/resolve.jq
    fi
fi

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

NACTOPUS_VERSION=$(read_version)
INDEX_URL=${NACTOPUS_INDEX_URL:-https://raw.githubusercontent.com/rootedetc/nactopus-demo-source/main/index.json}
DIRECTORY_URL=${NACTOPUS_DIRECTORY_URL:-https://raw.githubusercontent.com/rootedetc/Nactopus/main/sources-directory.json}
NACTOPUS_SOURCE_URL='https://github.com/rootedetc/Nactopus/releases/latest/download/nactopus-release.json'
SELF_UPDATE_URL=${NACTOPUS_SELF_UPDATE_URL:-$NACTOPUS_SOURCE_URL}
JQ=${NACTOPUS_JQ:-$ROOT/bin/jq}
[ -x "$JQ" ] || JQ=$(find_cmd jq 2>/dev/null)

fail() { printf '%s\n' "$*" >&2; exit 1; }
[ -n "$JQ" ] || fail 'jq is required: install /opt/nactopus/bin/jq.'

for path in "$RUN" "$RUN/req" "$RUN/broken" "$RUN/launch-req" "$RUN/cache" "$RUN/cache/sources" "$RUN/cache/directory.json" "$RUN/stage" "$RUN/img" "$RUN/launch" "$RUN/launch-leases" "$RUN/launch-results"; do
    [ ! -L "$path" ] || fail 'Unsafe runtime symlink.'
done
# Minimal NAND: only persistent package/config/state/etc live under $ROOT.
# All volatile caches, staging, progress, queue, media, and QML launch mirrors
# live in RAM ($RUN). Launch mirrors never alter the installed package layout.
mkdir -p "$ROOT/packages" "$ROOT/config" "$ROOT/state" "$ROOT/etc" \
    "$RUN" "$RUN/cache/sources" "$RUN/stage" "$RUN/img" \
    "$RUN/launch" "$RUN/launch-leases" "$RUN/launch-results" || fail 'Cannot create storage directories.'

chmod 755 "$ROOT" "$ROOT/packages" && chmod 700 "$ROOT/config" "$ROOT/state" || fail 'Cannot secure storage.'
chmod 755 "$RUN" "$RUN/img" "$RUN/launch" "$RUN/launch-leases" "$RUN/launch-results" 2>/dev/null || :
chmod 700 "$RUN/cache" "$RUN/cache/sources" "$RUN/stage" 2>/dev/null || :

SOURCES_FILE=$ROOT/etc/sources.json
SOURCES_CACHE=$RUN/cache/sources
SOURCES_STATUS=$RUN/sources-status.json
MERGED_CACHE=$RUN/cache/index.json
STAGE_ROOT=$RUN/stage
PROGRESS_FILE=$RUN/progress.json
QUEUE_FILE=$RUN/queue.json
SELF_UPDATE_STATUS=$RUN/self-update.json
MEDIA_DIR=$RUN/img
MEDIA_INDEX=$RUN/img/index.json
LAUNCH_ROOT=$RUN/launch
LAUNCH_LEASE_ROOT=$RUN/launch-leases
LAUNCH_RESULT_ROOT=$RUN/launch-results
LAUNCH_MAX_BYTES=${NACTOPUS_LAUNCH_MAX_BYTES:-67108864}
LAUNCH_MAX_MIRRORS=${NACTOPUS_LAUNCH_MAX_MIRRORS:-4}
LAUNCH_MAX_LEASES=${NACTOPUS_LAUNCH_MAX_LEASES:-8}
LAUNCH_LEASE_TTL=${NACTOPUS_LAUNCH_LEASE_TTL:-300}
case $LAUNCH_MAX_BYTES in ''|*[!0-9]*|0) LAUNCH_MAX_BYTES=67108864 ;; esac
case $LAUNCH_MAX_MIRRORS in ''|*[!0-9]*|0) LAUNCH_MAX_MIRRORS=4 ;; esac
case $LAUNCH_MAX_LEASES in ''|*[!0-9]*|0) LAUNCH_MAX_LEASES=8 ;; esac
case $LAUNCH_LEASE_TTL in ''|*[!0-9]*|0) LAUNCH_LEASE_TTL=300 ;; esac
BOOT_CHECKED_MARKER=$RUN/boot-update-checked
PROMPT_DISMISSED_MARKER=$RUN/update-prompt-dismissed
MEDIA_MAX_BYTES=2097152
MEDIA_MAX_FILES=8

write_progress() {
    [ -n "${NACTOPUS_JOB_ID:-}" ] || return 0
    _wp_phase=$1 _wp_pct=$2 _wp_detail=$3
    _wp_idx=${4:-${NACTOPUS_STEP_INDEX:-0}}
    _wp_total=${5:-${NACTOPUS_STEP_TOTAL:-0}}
    case $_wp_pct in ''|*[!0-9]*) _wp_pct=0 ;; esac
    case $_wp_idx in ''|*[!0-9]*) _wp_idx=0 ;; esac
    case $_wp_total in ''|*[!0-9]*) _wp_total=0 ;; esac
    _wp_elapsed=0
    case ${NACTOPUS_JOB_START_TS:-} in
        ''|*[!0-9]*) _wp_elapsed=0 ;;
        *)
            _wp_now=$(date +%s 2>/dev/null || printf '0')
            case $_wp_now in ''|*[!0-9]*) _wp_now=0 ;; esac
            _wp_elapsed=$((_wp_now - NACTOPUS_JOB_START_TS))
            [ "$_wp_elapsed" -ge 0 ] 2>/dev/null || _wp_elapsed=0
            ;;
    esac
    "$JQ" -cn \
        --arg id "${NACTOPUS_JOB_ID:-}" \
        --arg action "${NACTOPUS_JOB_ACTION:-}" \
        --arg pkg "${NACTOPUS_JOB_PACKAGE:-}" \
        --arg sid "${NACTOPUS_JOB_SOURCE_ID:-}" \
        --arg phase "$_wp_phase" \
        --argjson pct "$_wp_pct" \
        --arg detail "$_wp_detail" \
        --argjson step_index "$_wp_idx" \
        --argjson step_total "$_wp_total" \
        --argjson elapsed_s "$_wp_elapsed" \
        '{id:$id,action:$action,package:$pkg,source_id:$sid,phase:$phase,percent:$pct,detail:$detail,step_index:$step_index,step_total:$step_total,elapsed_s:$elapsed_s}' \
        > "$PROGRESS_FILE.$$" 2>/dev/null &&
        chmod 644 "$PROGRESS_FILE.$$" 2>/dev/null &&
        mv -f "$PROGRESS_FILE.$$" "$PROGRESS_FILE" 2>/dev/null || rm -f "$PROGRESS_FILE.$$"
}

# Strict PACKAGE_SPEC.md ID validation: ^[a-z][a-z0-9_]{0,63}$
valid_id() {
    case $1 in
        [a-z]*) ;;
        *) return 1;;
    esac
    case $1 in
        *[!a-z0-9_]*) return 1;;
    esac
    [ "${#1}" -le 64 ]
}

valid_semver() {
    case $1 in
        [0-9]*.[0-9]*.[0-9]*) ;;
        *) return 1 ;;
    esac
    _vs=$1
    _vs1=${_vs%%.*}; _vsr=${_vs#*.}
    case $_vsr in *.*.*) return 1;; esac
    _vs2=${_vsr%%.*}; _vs3=${_vsr#*.}
    case $_vs3 in *.*|'') return 1;; esac
    for _vsp in "$_vs1" "$_vs2" "$_vs3"; do
        case $_vsp in ''|0?*) return 1;; esac
        [ "${#_vsp}" -le 10 ] || return 1
        [ "$_vsp" -le 2147483647 ] 2>/dev/null || return 1
    done
    return 0
}

# Compare two semantic versions X.Y.Z numerically (-1, 0, 1). Fails on invalid input.
ver_cmp() {
    _a=$1 _b=$2
    valid_semver "$_a" && valid_semver "$_b" || return 1
    _a1=${_a%%.*}; _ar=${_a#*.}; _a2=${_ar%%.*}; _a3=${_ar#*.}
    _b1=${_b%%.*}; _br=${_b#*.}; _b2=${_br%%.*}; _b3=${_br#*.}
    if [ "$_a1" -gt "$_b1" ] 2>/dev/null; then printf '%s' 1; return 0; fi
    if [ "$_a1" -lt "$_b1" ] 2>/dev/null; then printf '%s' -1; return 0; fi
    if [ "$_a2" -gt "$_b2" ] 2>/dev/null; then printf '%s' 1; return 0; fi
    if [ "$_a2" -lt "$_b2" ] 2>/dev/null; then printf '%s' -1; return 0; fi
    if [ "$_a3" -gt "$_b3" ] 2>/dev/null; then printf '%s' 1; return 0; fi
    if [ "$_a3" -lt "$_b3" ] 2>/dev/null; then printf '%s' -1; return 0; fi
    printf '%s' 0
}

# Compare two semantic versions X.Y.Z numerically: returns 0 if $1 > $2
ver_gt() {
    _vc=$(ver_cmp "$1" "$2" 2>/dev/null) || return 1
    [ "$_vc" = 1 ]
}

firmware() {
    if [ -n "${NACTOPUS_FIRMWARE:-}" ]; then
        printf '%s' "$NACTOPUS_FIRMWARE"
    elif [ -r "$ROOT/firmware" ]; then
        IFS= read -r _fw < "$ROOT/firmware" || :
        printf '%s' "${_fw:-unknown}"
    elif [ -r "${NACTOPUS_FIRMWARE_FILE:-/etc/nactopus-firmware-version}" ]; then
        IFS= read -r _fw < "${NACTOPUS_FIRMWARE_FILE:-/etc/nactopus-firmware-version}" || :
        printf '%s' "${_fw:-unknown}"
    else
        printf unknown
    fi
}

wave() {
    if [ -n "${NACTOPUS_WAVE:-}" ]; then
        printf '%s' "$NACTOPUS_WAVE"
    elif [ -r "$ROOT/wave" ]; then
        IFS= read -r _w < "$ROOT/wave" || :
        printf '%s' "${_w:-unknown}"
    else
        printf unknown
    fi
}

# Return detected hardware tags as a JSON array (e.g. ["vp2"] or []).
hardware_json() {
    _raw=''
    if [ -n "${NACTOPUS_HARDWARE:-}" ]; then
        _raw=$NACTOPUS_HARDWARE
    elif [ -r "$ROOT/hardware" ]; then
        _raw=$(cat "$ROOT/hardware" 2>/dev/null || :)
    fi
    if [ -z "$_raw" ]; then
        printf '[]'
        return 0
    fi
    printf '%s\n' "$_raw" | tr ',\t\r\n ' '\n\n\n\n\n' | "$JQ" -R 'select(length > 0)' | "$JQ" -cs 'unique'
}

sha256_file() {
    if has_cmd sha256sum; then
        sha256sum "$1" | cut -d ' ' -f1
    elif has_cmd shasum; then
        shasum -a 256 "$1" | cut -d ' ' -f1
    elif has_cmd openssl; then
        openssl dgst -sha256 "$1" | sed 's/^.*= //'
    else
        fail 'No SHA-256 tool available.'
    fi
}

sha256_str() {
    if has_cmd sha256sum; then
        printf '%s' "$1" | sha256sum | cut -d ' ' -f1
    elif has_cmd shasum; then
        printf '%s' "$1" | shasum -a 256 | cut -d ' ' -f1
    elif has_cmd openssl; then
        printf '%s' "$1" | openssl dgst -sha256 | sed 's/^.*= //'
    else
        fail 'No SHA-256 tool available.'
    fi
}

sha256_file_opt() {
    [ -r "$1" ] || { printf ''; return 0; }
    sha256_file "$1" 2>/dev/null || printf ''
}

iso_utc_now() {
    date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date +%s
}

# SHA-256 of DER SubjectPublicKeyInfo, 64 lowercase hex digits.
# Uses openssl pkey -pubin -outform DER and checks both stages.
key_fingerprint() {
    _kf=$1
    has_cmd openssl || return 1
    [ -r "$_kf" ] || return 1
    _kf_der=$RUN/keyfp.$$.der
    if ! openssl pkey -pubin -in "$_kf" -outform DER > "$_kf_der" 2>/dev/null || [ ! -s "$_kf_der" ]; then
        rm -f "$_kf_der"
        return 1
    fi
    _kf_out=$(sha256_file "$_kf_der") || { rm -f "$_kf_der"; return 1; }
    rm -f "$_kf_der"
    case $_kf_out in *[!0-9a-f]*|'') return 1;; esac
    [ "${#_kf_out}" = 64 ] || return 1
    printf '%s' "$_kf_out"
}

# Compute payload_sha256 per PACKAGE_SPEC.md:
# For each regular file under payload/, sort archive-relative path in LC_ALL=C byte order,
# emit "<sha256>  <path>\n", then hash that stream with SHA-256.
compute_payload_sha256() {
    _dir=$1
    _tmp_list=$RUN/payload-sha.$$
    _tmp_files=$RUN/payload-files.$$
    : > "$_tmp_list" || return 1
    (cd "$_dir" && find payload -type f -print | sed 's|^\./||' | LC_ALL=C sort) > "$_tmp_files" || {
        rm -f "$_tmp_list" "$_tmp_files"
        return 1
    }
    while IFS= read -r _f; do
        _h=$(sha256_file "$_dir/$_f") || {
            rm -f "$_tmp_list" "$_tmp_files"
            return 1
        }
        printf '%s  %s\n' "$_h" "$_f" >> "$_tmp_list" || {
            rm -f "$_tmp_list" "$_tmp_files"
            return 1
        }
    done < "$_tmp_files"
    rm -f "$_tmp_files"
    _res=$(sha256_file "$_tmp_list") || {
        rm -f "$_tmp_list"
        return 1
    }
    rm -f "$_tmp_list"
    printf '%s\n' "$_res"
}

# Hash every regular package file for the QML generation. Package hooks may add
# files outside payload/, so hashing only the manifest payload is insufficient
# for arbitrary package-relative imports. launch_tree_safe rejects links,
# special files, CR/newline and traversal before this function is called.
compute_launch_tree_sha256() {
    _clt_dir=$1
    _clt_list=$RUN/launch-tree-sha.$$.list
    _clt_files=$RUN/launch-tree-sha.$$.files
    : > "$_clt_list" || return 1
    (cd "$_clt_dir" && find . -type f -print | sed 's|^\./||' | LC_ALL=C sort) > "$_clt_files" || {
        rm -f "$_clt_list" "$_clt_files"
        return 1
    }
    while IFS= read -r _clt_file; do
        _clt_hash=$(sha256_file "$_clt_dir/$_clt_file") || {
            rm -f "$_clt_list" "$_clt_files"
            return 1
        }
        printf '%s  %s\n' "$_clt_hash" "$_clt_file" >> "$_clt_list" || {
            rm -f "$_clt_list" "$_clt_files"
            return 1
        }
    done < "$_clt_files"
    rm -f "$_clt_files"
    _clt_res=$(sha256_file "$_clt_list") || {
        rm -f "$_clt_list"
        return 1
    }
    rm -f "$_clt_list"
    printf '%s\n' "$_clt_res"
}

current_boot_id() {
    _rescue=''
    [ "$ROOT" != /opt/nactopus ] || _rescue=/run/nactopus/boot-id
    for _file in "${NACTOPUS_BOOT_ID_FILE:-}" "$_rescue" "$ROOT/run/nactopus/boot-id" "$RUN/boot-id" /proc/sys/kernel/random/boot_id; do
        [ -r "$_file" ] || continue
        _bid=$(tr -d '[:space:]' < "$_file")
        [ -z "$_bid" ] || { printf '%s' "$_bid"; return; }
    done
    printf '%s' "${NACTOPUS_BOOT_ID:-}" | tr -d '[:space:]'
}

mark_reboot() {
    if "$JQ" -e '.requires_reboot == true' "$p/manifest.json" >/dev/null; then
        _bid=$(current_boot_id)
        printf '%s\n' "${_bid:-pending}" > "$p/REBOOT_PENDING" || return 1
    fi
}

check_package() {
    [ ! -e "$p/QUARANTINED" ] || fail 'Package is quarantined; disable or uninstall to recover.'
    [ ! -e "$p/INSTALLING" ] || fail 'Package installation incomplete.'
}

quarantine() {
    : > "$1/DISABLED"
    printf '%s\n' "$2" > "$1/QUARANTINED"
}

# NAC firmware ships OpenSSL 1.0.2k which cannot negotiate TLS 1.2+/modern ciphers with GitHub.
# Prefer bundled static ARMv7 curl + CA bundle under $ROOT/bin/curl and $ROOT/etc/ca-bundle.crt.
fetch() {
    _url=$1 _dest=$2 _max_bytes=${3:-${NACTOPUS_MAX_DOWNLOAD_BYTES:-33554432}} _max_time=${4:-120}
    case $_url in https://*) ;; *) fail 'Only HTTPS downloads are supported.';; esac
    if [ -x "$ROOT/bin/curl" ]; then
        _curl=$ROOT/bin/curl
    else
        _curl=$(find_cmd curl 2>/dev/null)
    fi
    [ -n "$_curl" ] || {
        echo 'No curl available. NAC firmware OpenSSL 1.0.2k requires a bundled static ARMv7 curl (/opt/nactopus/bin/curl) and CA bundle (/opt/nactopus/etc/ca-bundle.crt) for modern HTTPS.' >&2
        return 1
    }
    if [ -r "$ROOT/etc/ca-bundle.crt" ]; then
        "$_curl" -gfLsS --max-filesize "$_max_bytes" --connect-timeout 10 --max-time "$_max_time" --proto '=https' --proto-redir '=https' --cacert "$ROOT/etc/ca-bundle.crt" -o "$_dest" "$_url"
    else
        "$_curl" -gfLsS --max-filesize "$_max_bytes" --connect-timeout 10 --max-time "$_max_time" --proto '=https' --proto-redir '=https' -o "$_dest" "$_url"
    fi
}

index_ok() {
    [ -r "$1" ] && "$JQ" -se 'length == 1 and (.[0] |
        type == "object" and .schema_version == 1 and (.packages | type == "array") and
        ((has("repo")|not) or (.repo|type=="object")) and
        all(.packages[]; .id | type == "string" and test("^[a-z][a-z0-9_]{0,63}$")) and
        ([.packages[].id] | length == (unique | length)))' "$1" >/dev/null 2>&1
}

directory_ok() {
    [ -r "$1" ] && "$JQ" -se '
        def valid_https:
            type == "string" and
            test("\\Ahttps://[^/?#[:space:][:cntrl:]]+") and
            (test("[[:space:][:cntrl:]]") | not) and
            (test("[?#]") | not) and
            (test("://[^/]*@") | not);
        def valid_tags:
            type == "array" and length <= 5 and
            all(.[]; type == "string" and length > 0 and length <= 32 and (test("[[:cntrl:]]") | not));
        length == 1 and (.[0] |
            type == "object" and
            .schema_version == 1 and
            (.sources | type == "array") and
            all(.sources[]; type == "object" and
                (.id | type == "string" and test("^[a-z0-9][a-z0-9_-]{1,47}$")) and
                (.name | type == "string" and length > 0 and length <= 80) and
                (.author | type == "string" and length > 0 and length <= 60) and
                (.description | type == "string" and length > 0 and length <= 240) and
                (.url | valid_https) and
                ((has("homepage") | not) or (.homepage | valid_https)) and
                ((has("tags") | not) or (.tags | valid_tags)) and
                ((has("featured") | not) or (.featured | type == "boolean")) and
                ((has("bundled") | not) or (.bundled | type == "boolean"))) and
            ([.sources[].id] | length == (unique | length)) and
            ([.sources[].url] | length == (unique | length)))
    ' "$1" >/dev/null 2>&1
}

fetch_directory() {
    _fd_url=$DIRECTORY_URL
    printf '%s' "$_fd_url" | "$JQ" -Rse '
        test("\\Ahttps://[^/?#[:space:][:cntrl:]]+") and
        (test("[[:space:][:cntrl:]]") | not) and
        (test("[?#]") | not) and
        (test("://[^/]*@") | not)' >/dev/null 2>&1 ||
        fail 'Invalid directory URL.'
    _fd_tmp=$RUN/cache/directory.json.$$
    _fd_norm=$RUN/cache/directory.norm.$$
    _fd_cache=$RUN/cache/directory.json
    rm -f "$_fd_tmp" "$_fd_norm"
    if ! fetch "$_fd_url" "$_fd_tmp" 1048576 30; then
        rm -f "$_fd_tmp"
        fail 'Failed to fetch source directory.'
    fi
    if ! directory_ok "$_fd_tmp"; then
        rm -f "$_fd_tmp"
        fail 'Invalid source directory.'
    fi
    _fd_now=$(iso_utc_now)
    if ! "$JQ" -c --arg fetched_at "$_fd_now" '
        {
            ok: true,
            fetched_at: $fetched_at,
            sources: [.sources[] | {id, name, author, description, url}
                + (if has("homepage") then {homepage: .homepage} else {} end)
                + (if has("tags") then {tags: .tags} else {} end)
                + (if has("featured") then {featured: .featured} else {} end)
                + (if has("bundled") then {bundled: .bundled} else {} end)]
        }
    ' "$_fd_tmp" > "$_fd_norm" 2>/dev/null; then
        rm -f "$_fd_tmp" "$_fd_norm"
        fail 'Invalid source directory.'
    fi
    rm -f "$_fd_tmp"
    chmod 644 "$_fd_norm" 2>/dev/null || :
    if ! mv -f "$_fd_norm" "$_fd_cache" 2>/dev/null; then
        rm -f "$_fd_norm"
        fail 'Cannot cache source directory.'
    fi
    cat "$_fd_cache"
}

save_sources() {
    "$JQ" -e "$@" > "$SOURCES_FILE.$$" && chmod 644 "$SOURCES_FILE.$$" &&
        mv -f "$SOURCES_FILE.$$" "$SOURCES_FILE" || fail 'Cannot save sources.'
}

old_normalize_source_url() {
    "$JQ" -ner --arg u "$1" '
        $u | gsub("\\A[ \\r]+|[ \\r]+\\z";"") |
        select(test("\\Ahttps://[^/?#]") and (test("[[:space:][:cntrl:]]")|not)) |
        if test("\\Ahttps://github\\.com/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+/?\\z")
        then "https://raw.githubusercontent.com/" + (split("/")[3:5]|join("/")) + "/main/index.json"
        else . end'
}

normalize_source_url() {
    _nu_raw=$1
    [ "${#_nu_raw}" -le 2048 ] || return 1
    _nu_out=$(printf '%s' "$_nu_raw" | "$JQ" -Rrse '
        def safe_seg: test("^[A-Za-z0-9._-]+\\z") and . != "." and . != "..";
        def strip_git: if test("\\.git\\z") then .[0:-4] else . end;
        gsub("\\A[ \\r\\n\\t]+|[ \\r\\n\\t]+\\z";"") |
        select(test("[[:space:][:cntrl:]]") | not) |
        if test("\\Ahttps://github\\.com/"; "i") then
            (capture("\\Ahttps://github\\.com/(?<owner>[^/?#]*)/(?<repo>[^/?#]*)/?\\z"; "i") // null) as $m |
            if $m == null then empty
            elif (($m.owner | safe_seg) and (($m.repo | strip_git) | safe_seg)) then
                "https://github.com/" + $m.owner + "/" + ($m.repo | strip_git) +
                    "/releases/latest/download/nactopus.json"
            else empty end
        elif test("\\Ahttps://"; "i") then
            select(test("://[^/?#]+@") | not) |
            select(test("\\Ahttps://[^/?#]+") | true)
        elif test("\\A[A-Za-z0-9._-]+/[A-Za-z0-9._-]+\\z") then
            (split("/")) as $p |
            if (($p[0] | safe_seg) and (($p[1] | strip_git) | safe_seg)) then
                "https://github.com/" + $p[0] + "/" + ($p[1] | strip_git) +
                    "/releases/latest/download/nactopus.json"
            else empty end
        else empty end' 2>/dev/null) || return 1
    [ -n "$_nu_out" ] || return 1
    case $_nu_out in *$'\n'*) return 1;; esac
    printf '%s\n' "$_nu_out"
}

ensure_sources_file() {
    mkdir -p "$ROOT/etc" "$SOURCES_CACHE" || fail 'Cannot create source directories.'
    if [ ! -e "$SOURCES_FILE" ]; then
        save_sources -n --arg url "$INDEX_URL" --arg nurl "$NACTOPUS_SOURCE_URL" '{schema_version:1,sources:[
            {id:"official",name:"Nactopus Demo Source",url:$url,official:true,verified:false,enabled:true,removable:true},
            {id:"nactopus",name:"Nactopus",url:$nurl,official:true,enabled:true,removable:false,kind:"self_update"}]}'
    fi
    # Migrate stored legacy GitHub shorthand using the old normalizer before
    # applying new input rules; explicit raw index feeds are preserved. Seed
    # the built-in non-removable Nactopus self-update source when absent.
    _es_migrated=$("$JQ" -c --arg nurl "$NACTOPUS_SOURCE_URL" '
        .sources |= (map(
            if ((.url | type) == "string") and
               (.url | test("\\Ahttps://github\\.com/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+/?\\z")) then
                .url = ("https://raw.githubusercontent.com/" +
                    ((.url | gsub("^https://github\\.com/"; "") | gsub("/$"; "") | split("/") | join("/"))) +
                    "/main/index.json")
            else . end) |
            if any(.[]; type == "object" and .id == "nactopus") then .
            else . + [{id:"nactopus",name:"Nactopus",url:$nurl,official:true,enabled:true,removable:false,kind:"self_update"}] end)
    ' "$SOURCES_FILE" 2>/dev/null) || fail 'Invalid sources file.'
    if [ -n "$_es_migrated" ] && [ "$_es_migrated" != "$(cat "$SOURCES_FILE")" ]; then
        printf '%s\n' "$_es_migrated" > "$SOURCES_FILE.$$" && chmod 644 "$SOURCES_FILE.$$" &&
            mv -f "$SOURCES_FILE.$$" "$SOURCES_FILE" || fail 'Cannot save sources.'
    fi
    [ -e "$SOURCES_STATUS" ] || printf '{}\n' > "$SOURCES_STATUS" || fail 'Cannot initialize source status.'
    "$JQ" -se 'length==1 and (.[0] | .schema_version==1 and (.sources|type=="array") and
        all(.sources[]; (.id|test("^[a-z][a-z0-9_]{0,63}\\z")) and
            (.official == ((.id=="official") or (.id=="nactopus"))) and (.enabled|type=="boolean") and
            (.url|type=="string") and (.name|type=="string") and
            ((has("removable")|not) or (.removable|type=="boolean")) and
            ((has("featured")|not) or (.featured|type=="boolean")) and
            ((has("bundled")|not) or (.bundled|type=="boolean")) and
            ((has("kind")|not) or (.kind|type=="string"))) and
        ([.sources[].id]|length==(unique|length)))' "$SOURCES_FILE" >/dev/null || fail 'Invalid sources file.'
}

source_id_taken() {
    "$JQ" -e --arg id "$1" 'any(.sources[]; .id==$id)' "$SOURCES_FILE" >/dev/null && return 0
    for _metadata in "$ROOT"/packages/*/metadata.json; do
        [ -f "$_metadata" ] || continue
        "$JQ" -e --arg id "$1" --arg url "$2" '.source_id==$id and .source_url!=$url' "$_metadata" >/dev/null && return 0
    done
    return 1
}

derive_source_id() {
    _base=$("$JQ" -nr --arg u "$1" '
        $u | if startswith("https://raw.githubusercontent.com/") then split("/")[3:5]|join("/")
        elif startswith("https://github.com/") then
            (capture("\\Ahttps://github\\.com/(?<o>[A-Za-z0-9._-]+)/(?<r>[A-Za-z0-9._-]+)") // {o:"",r:""}) |
            if .o != "" then .o + "/" + .r else . end
        else . end | ascii_downcase | gsub("[^a-z0-9]+";"_") | gsub("^_|_$";"") |
        if test("^[a-z]") and .!="official" and .!="nactopus" then . else "src_"+. end | .[0:56]') || return 1
    _candidate=$_base
    _num=1
    while source_id_taken "$_candidate" "$1"; do
        _num=$((_num+1))
        _candidate=$_base"_"$_num
    done
    valid_id "$_candidate" && printf '%s\n' "$_candidate"
}

source_key_file() {
    if [ -r "$ROOT/etc/keys/$1.pub" ]; then
        printf '%s' "$ROOT/etc/keys/$1.pub"
    elif [ "$1" = official ] && [ -r "$ROOT/etc/publisher.pub" ]; then
        printf '%s' "$ROOT/etc/publisher.pub"
    fi
}

source_verified_now() {
    _sv_sid=$1
    _sv_key=$(source_key_file "$_sv_sid")
    [ -n "$_sv_key" ] || return 1
    [ -r "$SOURCES_CACHE/$_sv_sid.json" ] || return 1
    _sv_fp=$(key_fingerprint "$_sv_key") || return 1
    _sv_status=$("$JQ" -r --arg id "$_sv_sid" '
        .[$id] // {} |
        [(if .verified == true then "true" else "false" end),
         (.fingerprint // ""),
         (if .status == "synced" then "synced" else "" end)] | @tsv' "$SOURCES_STATUS" 2>/dev/null) || return 1
    IFS='	' read -r _sv_ver _sv_pf _sv_st <<EOF
$_sv_status
EOF
    [ "$_sv_st" = synced ] || return 1
    [ "$_sv_ver" = true ] || return 1
    [ -z "$_sv_pf" ] || [ "$_sv_pf" = "$_sv_fp" ] || return 1
    return 0
}

verify_index_sig() {
    _vid=$1 _vfile=$2 _vurl=$3
    _VP_VERIFIED=0 _VP_ERROR='' _VP_CODE='' _VP_FINGERPRINT=''
    _vkey=$(source_key_file "$_vid")
    [ -n "$_vkey" ] || return 0
    _vfp=$(key_fingerprint "$_vkey") || {
        _VP_ERROR='Invalid pinned publisher key.'
        _VP_CODE='bad_signature'
        return 1
    }
    _VP_FINGERPRINT=$_vfp
    if ! fetch "$_vurl.sig" "$_vfile.sig" 65536 60; then
        rm -f "$_vfile.sig"
        _VP_ERROR='Catalog signature is missing or unavailable.'
        _VP_CODE='unsigned'
        return 1
    fi
    if ! openssl dgst -sha256 -verify "$_vkey" -signature "$_vfile.sig" "$_vfile" >/dev/null 2>&1; then
        rm -f "$_vfile.sig"
        _VP_ERROR='Catalog signature verification failed.'
        _VP_CODE='bad_signature'
        return 1
    fi
    rm -f "$_vfile.sig"
    _VP_VERIFIED=1
    return 0
}

record_status() {
    _rs_id=$1 _rs_status=$2 _rs_msg=$3 _rs_code=${4:-} _rs_http=${5:-} _rs_ver=${6:-false} _rs_fp=${7:-}
    _rs_now=$(date +%s)
    _rs_utc=$(iso_utc_now)
    "$JQ" --arg id "$_rs_id" --arg status "$_rs_status" --arg msg "$_rs_msg"         --arg code "$_rs_code" --arg http "$_rs_http" --arg verified "$_rs_ver" --arg fp "$_rs_fp"         --argjson now "$_rs_now" --arg utc "$_rs_utc" '
        if $status == "remove" then del(.[$id])
        else
            (.[$id] // {}) as $old |
            if $status == "synced" then
                .[$id] = {status:"synced", error:"", error_code:null, http_status:null,
                    last_sync:$now, last_success:$utc, last_attempt:$utc,
                    verified:($verified == "true"),
                    fingerprint:(if $fp == "" then null else $fp end), stale:false}
            elif $status == "stale" then
                .[$id] = {status:"stale", error:$msg,
                    error_code:(if $code == "" then "error" else $code end),
                    http_status:(if $http == "" then null else ($http | tonumber? // null) end),
                    last_sync:($old.last_sync // 0), last_success:($old.last_success // null),
                    last_attempt:$utc, verified:($old.verified // false),
                    fingerprint:($old.fingerprint // (if $fp == "" then null else $fp end)),
                    stale:true}
            else
                .[$id] = {status:$status, error:$msg,
                    error_code:(if $code == "" then "error" else $code end),
                    http_status:(if $http == "" then null else ($http | tonumber? // null) end),
                    last_sync:($old.last_sync // 0), last_success:($old.last_success // null),
                    last_attempt:$utc, verified:false,
                    fingerprint:(if $fp == "" then ($old.fingerprint // null) else $fp end),
                    stale:false}
            end
        end' "$SOURCES_STATUS" > "$SOURCES_STATUS.$$" &&
        chmod 644 "$SOURCES_STATUS.$$" &&
        mv -f "$SOURCES_STATUS.$$" "$SOURCES_STATUS" || fail 'Cannot save source status.'
}

sync_one_source() {
    _temp=$SOURCES_CACHE/$1.tmp.$$.$2
    _temp=$SOURCES_CACHE/$1.tmp.$$
    _cache=$SOURCES_CACHE/$1.json
    _sync_code='offline' _sync_msg='Download failed.' _sync_http=''
    if ! _normalized=$(normalize_source_url "$2"); then
        _sync_code='invalid_input' _sync_msg='Invalid source URL.'
    elif ! fetch "$_normalized" "$_temp"; then
        _sync_code='offline' _sync_msg='Download failed.'
    elif ! index_ok "$_temp"; then
        _sync_code='invalid_catalog' _sync_msg='Invalid catalog.'
    elif ! verify_index_sig "$1" "$_temp" "$_normalized"; then
        _sync_code=${_VP_CODE:-bad_signature} _sync_msg=${_VP_ERROR:-Catalog signature verification failed.}
    else
        if mv -f "$_temp" "$_cache" 2>/dev/null; then
            record_status "$1" synced '' '' '' "$_VP_VERIFIED" "$_VP_FINGERPRINT"
            return 0
        fi
        _sync_code='error' _sync_msg='Cannot save index.'
    fi
    rm -f "$_temp" "$_temp.sig"
    _status=error
    if index_ok "$_cache"; then _status=stale; fi
    record_status "$1" "$_status" "$_sync_msg" "$_sync_code" "$_sync_http" false "$_VP_FINGERPRINT"
    printf '%s: %s\n' "$1" "$_sync_msg" >&2
    return 1
}

enabled_ids() {
    "$JQ" -r '.sources | (map(select(.official)) + map(select(.official|not)))[] |
        select(.enabled) | .id' "$SOURCES_FILE"
}

# Stream one package object per line from enabled source caches.
package_rows() {
    for _sid in "$@"; do
        _file=$SOURCES_CACHE/$_sid.json
        index_ok "$_file" || continue
        "$JQ" -c --arg id "$_sid" --slurpfile cfg "$SOURCES_FILE" '
            ($cfg[0].sources[] | select(.id==$id)) as $s |
            .packages[] + {source_id:$id,source_name:$s.name,official:$s.official,verified:false}
        ' "$_file" || return 1
    done
}

# Enriched source rows (JSON array stdout). Sourced helpers may override this.
source_rows() {
    ensure_sources_file
    _sr_rows=$RUN/source-rows.$$
    : > "$_sr_rows" || return 1
    "$JQ" -r '.sources[] | [.id, .name, .url, (if .official then "1" else "0" end), (if .enabled then "1" else "0" end), (if .featured == true then "1" else "0" end), (if .bundled == true then "1" else "0" end)] | @tsv' "$SOURCES_FILE" > "$RUN/source-list.$$" || return 1
    while IFS='	' read -r _sid _sname _surl _sofficial _senabled _sfeatured _sbundled; do
        [ -n "$_sid" ] || continue
        _sel=disabled
        _sst='never' _serr='' _slast=0 _slsucc='' _slatt='' _scode='' _shttp='' _sverified=false _sfp=''
        if [ -r "$SOURCES_STATUS" ]; then
            _st=$("$JQ" -r --arg id "$_sid" '
                .[$id] // {} | [
                  (.status // "never"), (.error // ""), ((.last_sync // 0)|tostring),
                  (.last_success // ""), (.last_attempt // ""), (.error_code // ""),
                  (if (.http_status | type) == "number" then (.http_status|tostring) else "" end),
                  (if .verified == true then "true" else "false" end), (.fingerprint // "")
                ] | @tsv' "$SOURCES_STATUS" 2>/dev/null) || _st=''
            IFS='	' read -r _sst _serr _slast _slsucc _slatt _scode _shttp _sverified _sfp <<EOF
$_st
EOF
        fi
        case $_sst in ''|*[!a-z_]*) _sst=never;; esac
        case $_slast in ''|*[!0-9]*) _slast=0;; esac
        _cache_ok=0
        if index_ok "$SOURCES_CACHE/$_sid.json"; then _cache_ok=1; fi
        _pcount=0 _sdesc=''
        if [ "$_cache_ok" = 1 ]; then
            _pcount=$("$JQ" -r '.packages | length' "$SOURCES_CACHE/$_sid.json" 2>/dev/null || printf 0)
            _sdesc=$("$JQ" -r '.repo.description | if type == "string" then . else "" end' "$SOURCES_CACHE/$_sid.json" 2>/dev/null || printf '')
        fi
        _key=$(source_key_file "$_sid")
        _curfp=''
        if [ -n "$_key" ]; then _curfp=$(key_fingerprint "$_key" 2>/dev/null || printf ''); fi
        if [ "$_senabled" = 1 ]; then
            _sel=$_sst
            [ "$_cache_ok" = 1 ] || [ "$_sel" = stale ] || _sel="error"
        fi
        _stale=false
        if [ "$_senabled" = 1 ] && [ "$_cache_ok" = 1 ]; then
            case $_sst in
                synced|never) ;;
                *) _stale=true ;;
            esac
        fi
        _ver=false
        if [ "$_senabled" = 1 ] && [ -n "$_curfp" ] && [ "$_sverified" = true ] && [ "$_cache_ok" = 1 ]; then
            if [ -z "$_sfp" ] || [ "$_sfp" = "$_curfp" ]; then _ver=true; fi
        fi
        if [ "$_sel" = disabled ]; then _stale=false; fi
        if [ "$_cache_ok" = 1 ]; then _sel=$_sel; elif [ "$_senabled" != 1 ]; then _sel=disabled; fi
        _lattrs=null; _lat=null; _ls=null
        [ -n "$_slsucc" ] && _ls="\"$_slsucc\""
        [ -n "$_slatt" ] && _lat="\"$_slatt\""
        _code_json=null; [ -n "$_scode" ] && _code_json="\"$_scode\""
        _http_json=null; [ -n "$_shttp" ] && _http_json=$_shttp
        _fp_json=null; [ -n "$_curfp" ] && _fp_json="\"$_curfp\""
        _browse=true; [ "$_ver" = true ] && _browse=false
        _install_allowed=$_ver
        "$JQ" -cn --arg id "$_sid" --arg name "$_sname" --arg url "$_surl"             --argjson official "$([ "$_sofficial" = 1 ] && echo true || echo false)"             --argjson featured "$([ "$_sfeatured" = 1 ] && echo true || echo false)"             --argjson bundled "$([ "$_sbundled" = 1 ] && echo true || echo false)"             --argjson verified "$_ver" --argjson install_allowed "$_install_allowed" --argjson enabled "$([ "$_senabled" = 1 ] && echo true || echo false)"             --arg status "$_sel" --arg error "$_serr" --argjson last_sync "$_slast"             --argjson stale "$_stale" --argjson last_success "$_ls" --argjson last_attempt "$_lat"             --argjson error_code "$_code_json" --argjson http_status "$_http_json"             --argjson fingerprint "$_fp_json" --argjson browse_only "$_browse"             --arg description "$_sdesc" --argjson package_count "$_pcount"             '{id:$id,name:$name,url:$url,official:$official,featured:$featured,bundled:$bundled,verified:$verified,install_allowed:$install_allowed,enabled:$enabled,
              status:$status,error:$error,last_sync:$last_sync,stale:$stale,
              last_success:$last_success,last_attempt:$last_attempt,
              error_code:$error_code,http_status:$http_status,
              fingerprint:$fingerprint,browse_only:$browse_only,
              description:$description,package_count:$package_count}' >> "$_sr_rows" || {
            rm -f "$_sr_rows" "$RUN/source-list.$$"; return 1; }
    done < "$RUN/source-list.$$"
    rm -f "$RUN/source-list.$$"
    "$JQ" -s '.' "$_sr_rows"
    _sr_rc=$?
    rm -f "$_sr_rows"
    return "$_sr_rc"
}

list_sources() {
    source_rows
}

merged_catalog() {
    package_rows $(enabled_ids) > "$RUN/rows.$$" || return 1
    "$JQ" -s '{schema_version:1,packages:.}' "$RUN/rows.$$"
    _result=$?
    rm -f "$RUN/rows.$$"
    return "$_result"
}

rebuild_merged_cache() {
    merged_catalog > "$RUN/cache/index.$$" &&
        mv -f "$RUN/cache/index.$$" "$MERGED_CACHE" || fail 'Cannot publish catalog.'
}

select_index() {
    ensure_sources_file
    for sid in $(enabled_ids); do
        [ -z "$2" ] || [ "$sid" = "$2" ] || continue
        index=$SOURCES_CACHE/$sid.json
        index_ok "$index" || continue
        "$JQ" -e --arg id "$1" 'any(.packages[]; .id==$id)' "$index" >/dev/null && return 0
    done
    fail 'Package unavailable in enabled source caches.'
}

installed_source() {
    if [ -e "$1/metadata.json" ]; then
        "$JQ" -ce 'if has("source_id") then
            {source_id,source_name,official,verified:(.official==true)} else {source_id:"official",source_name:"Nactopus Demo Source",official:true,verified:true} end' "$1/metadata.json"
    else
        printf '%s\n' '{"source_id":"official","source_name":"Nactopus Demo Source","official":true,"verified":true}'
    fi
}

manifest_file() {
    if [ -r "$1/manifest.json" ]; then
        printf '%s' "$1/manifest.json"
    elif [ -r "$1/metadata.json" ]; then
        printf '%s' "$1/metadata.json"
    else
        return 1
    fi
}

# Validate settings_schema and output default settings JSON object.
schema_defaults() {
    _mf=$1
    "$JQ" -ce '
        def valid_key: type == "string" and (length >= 1 and length <= 64) and test("^[a-z][a-z0-9_]*$");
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
        .settings_schema as $s |
        if ($s | type != "array") then error("Invalid settings_schema") else . end |
        reduce $s[] as $c ({};
            if ($c.key | valid_key) | not then error("Invalid control key")
            elif ($c.label | type != "string" or length == 0) then error("Invalid control label")
            elif has($c.key) then error("Duplicate control key")
            elif (valid_val($c; $c.default) | not) then error("Invalid control default for " + $c.key)
            else . + {($c.key): $c.default}
            end
        )
    ' "$_mf"
}

# Validate a JSON object of settings against manifest settings_schema and merge into current config.
validate_and_merge_config() {
    _mf=$1 _cfg=$2 _updates=$3
    schema_defaults "$_mf" >/dev/null || return 1
    "$JQ" -ce --argjson migrate "${4:-false}" --argjson updates "$_updates" --slurpfile cur "$_cfg" '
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
        if ($updates | type != "object") then error("Settings update must be a JSON object") else . end |
        (.settings_schema | map({(.key): .}) | add // {}) as $schema |
        ($cur[0] // {}) as $base |
        reduce ($updates | keys[]) as $k ($base;
            if $migrate and (($schema | has($k) | not) or (valid_val($schema[$k]; $updates[$k]) | not)) then .
            elif ($schema | has($k)) | not then error("Unknown setting key: " + $k)
            elif (valid_val($schema[$k]; $updates[$k]) | not) then error("Invalid value for setting: " + $k)
            else .[$k] = $updates[$k]
            end
        )
    ' "$_mf"
}

# Host fallback when setsid is unavailable. Capture descendants before
# terminating their parent, since the kernel may immediately reparent them.
hook_children() {
    while read -r _child _parent; do
        [ "$_parent" = "$1" ] || continue
        printf '%s\n' "$_child"
        (hook_children "$_child")
    done < "$RUN/hook-ps.$$"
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

clamp_hook_timeout() {
    _cht_val=$1 _cht_fallback=${2:-60}
    case $_cht_val in
        ''|*[!0-9]*) _cht_val=$_cht_fallback ;;
    esac
    [ "$_cht_val" -ge 10 ] 2>/dev/null || _cht_val=10
    [ "$_cht_val" -le 300 ] 2>/dev/null || _cht_val=300
    printf '%s' "$_cht_val"
}

run_hook() {
    _p=$1 _id=$2 _hook=$3
    [ -f "$_p/$_hook" ] && [ ! -L "$_p/$_hook" ] || {
        printf 'Package missing hook: %s\n' "$_hook" >&2
        return 1
    }
    _t=$(clamp_hook_timeout "${NACTOPUS_HOOK_TIMEOUT:-60}" 60)
    if [ -r "$_p/manifest.json" ] && [ ! -L "$_p/manifest.json" ]; then
        _mt=$("$JQ" -r 'if has("hook_timeout_seconds") and (.hook_timeout_seconds | type) == "number" then (.hook_timeout_seconds | floor | tostring) else "" end' "$_p/manifest.json" 2>/dev/null || printf '')
        case $_mt in
            ''|*[!0-9]*) ;;
            *) _t=$(clamp_hook_timeout "$_mt" "$_t") ;;
        esac
    fi
    _copy=$RUN/hook-config.$$
    cp "$ROOT/config/$_id.json" "$_copy" && chmod 444 "$_copy" || return 1
    _fw_env=$(firmware)
    _ni_env=${NACTOPUS_NONINTERACTIVE:-1}
    _session=''
    has_cmd setsid && _session=setsid
    (
        cd "$_p" &&
        export NACTOPUS_CONFIG="$_copy" \
            NACTOPUS_NONINTERACTIVE="$_ni_env" \
            NACTOPUS_FIRMWARE="$_fw_env" \
            NACTOPUS_NO_REBOOT=1 \
            NACTOPUS_RUN="$RUN" \
            NACTOPUS_ROOT="$ROOT" \
            NACTOPUS_PKG_ID="$_id" &&
        { [ -z "${NACTOPUS_ANSWERS+x}" ] || export NACTOPUS_ANSWERS; } &&
        exec $_session sh "./$_hook"
    ) >&2 &
    _pid=$!
    _elapsed=0
    while kill -0 "$_pid" 2>/dev/null; do
        if [ "$_elapsed" -ge "$_t" ]; then
            _children=''
            if [ -n "$_session" ]; then
                kill -TERM "-$_pid" 2>/dev/null || :
            else
                collect_pid_ppid "$RUN/hook-ps.$$"
                _children=$(hook_children "$_pid")
                rm -f "$RUN/hook-ps.$$"
                for _child in $_children; do kill -TERM "$_child" 2>/dev/null || :; done
            fi
            kill -TERM "$_pid" 2>/dev/null || :
            sleep 1
            [ -z "$_session" ] || kill -KILL "-$_pid" 2>/dev/null || :
            for _child in $_children; do kill -KILL "$_child" 2>/dev/null || :; done
            kill -KILL "$_pid" 2>/dev/null || :
            rm -f "$_copy"
            wait "$_pid" 2>/dev/null || :
            printf 'Hook %s for %s timed out after %ss.\n' "$_hook" "$_id" "$_t" >&2
            return 124
        fi
        sleep 1
        _elapsed=$((_elapsed + 1))
    done
    wait "$_pid"
    _rc=$?
    rm -f "$_copy"
    return "$_rc"
}

# Stage, verify archive, manifest, and payload_sha256 into $work/content.
# Sets global $STAGED_DIR=$work/content. Caller must manage $work cleanup.
stage_and_verify() {
    _id=$1 _index=$2 _work=$3
    _fw=$(firmware)
    [ "$_fw" != unknown ] || fail 'Firmware is unknown; cannot check compatibility.'
    _hw=$(hardware_json)

    # Refuse example: true entries
    "$JQ" -e --arg id "$_id" '.packages[] | select(.id == $id) | (.example != true)' "$_index" >/dev/null || fail 'Example packages cannot be installed.'

    # Firmware exact match
    "$JQ" -e --arg id "$_id" --arg fw "$_fw" '.packages[] | select(.id == $id) | (.firmware | type == "array" and index($fw) != null)' "$_index" >/dev/null || fail 'Package is incompatible with this firmware.'

    # Hardware compatibility check: if manifest.hardware is nonempty, require >= 1 matching tag
    "$JQ" -e --arg id "$_id" --argjson hw "$_hw" '
        .packages[] | select(.id == $id) |
        ((.hardware // []) | type == "array") and
        (if ((.hardware // []) | length) == 0 then true
         else ((.hardware // []) | any(. as $t | ($hw | index($t)) != null))
         end)
    ' "$_index" >/dev/null || fail 'Package is incompatible with this hardware.'

    _url=$("$JQ" -r --arg id "$_id" '.packages[] | select(.id == $id) | .url // empty' "$_index")
    _expected=$("$JQ" -r --arg id "$_id" '.packages[] | select(.id == $id) | .sha256 // empty' "$_index")
    case $_expected in *[!0-9a-f]*|'') fail 'Invalid SHA-256 in index.';; esac
    [ "${#_expected}" = 64 ] || fail 'Invalid SHA-256 in index.'

    write_progress downloading 15 "Downloading $_id..."
    fetch "$_url" "$_work/archive.tar.gz" || fail 'Download failed; check TLS, CA bundle, clock and connectivity.'
    write_progress verifying 45 "Verifying $_id..."
    _actual=$(sha256_file "$_work/archive.tar.gz")
    [ "$_actual" = "$_expected" ] || fail 'Archive SHA-256 mismatch.'

    # Inspect archive before extraction
    _max_bytes=${NACTOPUS_MAX_ARCHIVE_BYTES:-33554432}
    case $_max_bytes in ''|*[!0-9]*) _max_bytes=33554432 ;; esac
    (gzip -dc "$_work/archive.tar.gz" && : > "$_work/gzip-ok") |
        head -c "$((_max_bytes + 1))" > "$_work/archive.tar" || fail 'Cannot expand archive.'
    [ -f "$_work/gzip-ok" ] || fail 'Corrupt or oversized gzip archive.'
    _expanded=$(wc -c < "$_work/archive.tar" | tr -d ' ')
    case $_expanded in ''|*[!0-9]*) fail 'Cannot determine expanded archive size.' ;; esac
    [ "$_expanded" -le "$_max_bytes" ] 2>/dev/null || fail 'Archive exceeds expanded size limit.'
    rm -f "$_work/archive.tar.gz"

    tar -tf "$_work/archive.tar" > "$_work/names" || fail 'Invalid archive.'
    tar -tvf "$_work/archive.tar" > "$_work/types" || fail 'Cannot inspect archive.'

    # Limit file count
    _fcount=$(wc -l < "$_work/names" | tr -d ' ')
    [ "$_fcount" -le 512 ] 2>/dev/null || fail 'Archive exceeds file count limit.'

    # Reject CR in paths
    if grep "$(printf '\r')" "$_work/names" >/dev/null 2>&1; then
        fail 'Archive path contains CR.'
    fi

    # Reject unsafe paths
    while IFS= read -r _name; do
        case $_name in *//*|*..*|*\\*) fail 'Unsafe archive path.';; esac
        _name=${_name#./}
        _name=${_name%/}
        case $_name in
            */.*) fail 'Unsafe archive path.';;
            manifest.json|install.sh|enable.sh|apply.sh|disable.sh|uninstall.sh|payload|payload/*) ;;
            *) fail 'Unexpected archive entry.';;
        esac
    done < "$_work/names"

    # Reject duplicate paths
    sed 's|^\./||; s|/$||' "$_work/names" | LC_ALL=C sort > "$_work/names.sorted"
    if [ -n "$(uniq -d "$_work/names.sorted")" ]; then
        fail 'Archive contains duplicate paths.'
    fi

    # Reject links and special files
    while IFS= read -r _line; do
        case $_line in
            *' -> '*|*' link to '*) fail 'Archive contains a link.';;
            -*|d*) ;;
            *) fail 'Archive contains a link or special file.';;
        esac
    done < "$_work/types"

    write_progress extracting 65 "Extracting $_id..."
    mkdir "$_work/content" || fail 'Cannot stage package.'
    tar -xf "$_work/archive.tar" -C "$_work/content" || fail 'Extraction failed.'
    rm -f "$_work/archive.tar"

    # Verify required files exist
    [ -f "$_work/content/manifest.json" ] || fail 'Archive missing manifest.json.'
    for _hook in install.sh enable.sh apply.sh disable.sh uninstall.sh; do
        [ -f "$_work/content/$_hook" ] || fail "Archive missing required hook: $_hook"
    done
    [ -d "$_work/content/payload" ] || fail 'Archive missing payload/ directory.'

    # Verify icon is under payload/ and exists
    "$JQ" -se 'length == 1 and (.[0] | type == "object")' "$_work/content/manifest.json" >/dev/null || fail 'Invalid manifest.'
    _icon=$("$JQ" -r '.icon // empty' "$_work/content/manifest.json" 2>/dev/null)
    case $_icon in
        payload/*.png) ;;
        *) fail 'Invalid manifest icon path (must be payload/*.png).';;
    esac
    case $_icon in *..*|*//*) fail 'Unsafe manifest icon path.';; esac
    [ -f "$_work/content/$_icon" ] || fail "Declared icon missing: $_icon"

    # Extract catalog entry and compare against embedded manifest.json (including optional rich fields)
    "$JQ" --arg id "$_id" '.packages[] | select(.id == $id)' "$_index" > "$_work/catalog-entry.json" || fail 'Cannot extract catalog entry.'
    "$JQ" -e --slurpfile cat "$_work/catalog-entry.json" '
        def valid_https: type == "string" and test("\\Ahttps://[^/?#]") and (test("[[:space:][:cntrl:]]") | not);
        def valid_summary: (. == null) or (type == "string" and length > 0);
        def valid_changelog:
            (. == null) or
            (type == "string" and length > 0) or
            (type == "array" and all(
                (type == "string" and length > 0) or
                (type == "object" and
                    (.version | type == "string" and length > 0) and
                    (.notes | type == "string" and length > 0))
            ));
        def valid_screenshots: (. == null) or (type == "array" and length <= 4 and all(valid_https));
        def valid_icon_url: (. == null) or valid_https;
        ($cat[0]) as $c |
        (.id == $c.id) and
        (.name == $c.name) and
        (.name | type == "string" and length > 0) and
        (.author == $c.author) and
        (.author | type == "string" and length > 0) and
        (.description == $c.description) and
        (.description | type == "string" and length > 0) and
        (.version == $c.version) and
        (.version | type == "string" and test("^[0-9]+\\.[0-9]+\\.[0-9]+$")) and
        (.category == $c.category) and
        (.category as $cat_val | ["app","interface","audio","camera","utility"] | index($cat_val) != null) and
        (.firmware | type == "array") and (.firmware == $c.firmware) and
        (.hardware | type == "array") and (.hardware == $c.hardware) and
        (.conflicts | type == "array") and (.conflicts == $c.conflicts) and
        (.requires_reboot == $c.requires_reboot) and
        (.requires_reboot | type == "boolean") and
        (.icon == $c.icon) and
        (.settings_schema | type == "array") and (.settings_schema == $c.settings_schema) and
        (.sha256 == $c.payload_sha256) and
        (.sha256 | type == "string" and length == 64 and test("^[0-9a-f]{64}$")) and
        ((.summary // null) | valid_summary) and
        (($c.summary // null) | valid_summary) and
        ((.summary // null) == ($c.summary // null)) and
        ((.changelog // null) | valid_changelog) and
        (($c.changelog // null) | valid_changelog) and
        ((.changelog // null) == ($c.changelog // null)) and
        ((.screenshots // null) | valid_screenshots) and
        (($c.screenshots // null) | valid_screenshots) and
        ((.screenshots // null) == ($c.screenshots // null)) and
        ((.icon_url // null) | valid_icon_url) and
        (($c.icon_url // null) | valid_icon_url) and
        ((.icon_url // null) == ($c.icon_url // null)) and
        ((has("entrypoint")) == ($c | has("entrypoint"))) and
        (if has("entrypoint") then (.entrypoint == $c.entrypoint) else true end) and
        ((has("depends")) == ($c | has("depends"))) and
        (if has("depends") then (.depends == $c.depends) else true end) and
        ((has("lockstep")) == ($c | has("lockstep"))) and
        (if has("lockstep") then (.lockstep == $c.lockstep) else true end) and
        ((has("min_manager")) == ($c | has("min_manager"))) and
        (if has("min_manager") then (.min_manager == $c.min_manager) else true end)
    ' "$_work/content/manifest.json" >/dev/null || fail 'Embedded manifest.json does not match catalog entry.'

    # Validate optional manifest fields with the shared resolver rules.
    if [ -z "${RESOLVE_JQ:-}" ] || [ ! -r "$RESOLVE_JQ" ]; then
        fail 'Resolver helper resolve.jq is unavailable.'
    fi
    _opt_val=$("$JQ" -c '{mode:"validate", package:.}' "$_work/content/manifest.json" |
        "$JQ" -c -f "$RESOLVE_JQ" 2>/dev/null) || fail 'Cannot validate optional manifest fields.'
    if ! printf '%s' "$_opt_val" | "$JQ" -e '.ok == true' >/dev/null 2>&1; then
        _opt_msg=$(printf '%s' "$_opt_val" | "$JQ" -r '.message // "Invalid optional manifest fields."' 2>/dev/null || printf 'Invalid optional manifest fields.')
        fail "$_opt_msg"
    fi
    _mver=$("$JQ" -r '.version // ""' "$_work/content/manifest.json")
    valid_semver "$_mver" || fail 'Invalid manifest version.'
    _minm=$("$JQ" -r '.min_manager // "0.0.0"' "$_work/content/manifest.json")
    if ver_gt "$_minm" "$NACTOPUS_VERSION"; then
        fail "Package requires Nactopus manager $_minm or newer."
    fi
    _entrypoint=$("$JQ" -r '.entrypoint // empty' "$_work/content/manifest.json")
    if [ -n "$_entrypoint" ]; then
        case $_entrypoint in
            payload/*.qml) ;;
            *) fail 'Invalid manifest entrypoint path.';;
        esac
        case "/$_entrypoint/" in
            *'//'*|*'/../'*|*'/./'*) fail 'Unsafe manifest entrypoint path.';;
        esac
        [ -f "$_work/content/$_entrypoint" ] && [ ! -L "$_work/content/$_entrypoint" ] ||
            fail "Declared entrypoint missing or not a regular file: $_entrypoint"
    fi

    # Verify settings_schema defaults are valid
    schema_defaults "$_work/content/manifest.json" > "$_work/defaults.json" || fail 'Invalid settings_schema in manifest.json.'

    # Compute and verify payload_sha256
    _expected_payload=$("$JQ" -r '.sha256' "$_work/content/manifest.json")
    _actual_payload=$(compute_payload_sha256 "$_work/content")
    [ "$_actual_payload" = "$_expected_payload" ] || fail 'Payload SHA-256 mismatch.'
    write_progress verifying 75 "Verified $_id payload."

    "$JQ" --arg sid "$sid" --slurpfile cfg "$SOURCES_FILE" '
        ($cfg[0].sources[] | select(.id==$sid)) as $s |
        del(.install_allowed, .source_install_allowed, .source_verified,
            .source_enabled, .source_stale, .source_key_changed,
            .verified, .stale, .browse_only, .unsigned, .key_changed,
            .signature_verified, .signature_status) |
        . + {source_id:$sid,source_name:$s.name,source_url:$s.url,official:$s.official}
    ' "$_work/catalog-entry.json" > "$_work/content/metadata.json" || fail 'Cannot save metadata.'
    STAGED_DIR=$_work/content
    touch "$STAGED_DIR/DISABLED" "$STAGED_DIR/INSTALLING" &&
        chmod 755 "$STAGED_DIR" && chmod -R a+rX "$STAGED_DIR/payload" || fail 'Cannot prepare staged package.'
}

self_update_key_file() {
    for _suk_file in "$ROOT/etc/self-update.pub" "$ROOT/etc/keys/nactopus.pub" "$ROOT/etc/publisher.pub"; do
        if [ -f "$_suk_file" ] && [ ! -L "$_suk_file" ] && [ -r "$_suk_file" ]; then
            printf '%s' "$_suk_file"
            return 0
        fi
    done
    return 0
}

verify_self_update_sig() {
    _su_file=$1 _su_url=$2
    _su_key=$(self_update_key_file)
    # Fail closed: manager self-update requires a readable provisioned pin
    # and a valid detached signature; no pin is never a successful verify.
    [ -n "$_su_key" ] || return 1
    fetch "${_su_url}.sig" "${_su_file}.sig" 65536 30 &&
        openssl dgst -sha256 -verify "$_su_key" -signature "${_su_file}.sig" "$_su_file" >/dev/null 2>&1
    _su_vrc=$?
    rm -f "${_su_file}.sig"
    return "$_su_vrc"
}

validate_self_update_manifest() {
    [ -r "$1" ] && "$JQ" -se '
        def valid_https: type == "string" and test("\\Ahttps://[^/?#]") and (test("[[:space:][:cntrl:]]") | not);
        def valid_reinstall_instructions:
            type == "string" and length > 0 and length <= 4096 and (test("[[:cntrl:]]") | not);
        length == 1 and (.[0] |
            type == "object" and
            .schema_version == 1 and
            (.version | type == "string" and test("^[0-9]+\\.[0-9]+\\.[0-9]+\\z")) and
            (.firmware | type == "array" and length > 0 and all(type == "string" and length > 0)) and
            (.url | valid_https) and
            (.sha256 | type == "string" and length == 64 and test("^[0-9a-f]{64}\\z")) and
            ((has("changelog") | not) or (.changelog == null) or (.changelog | type == "string")) and
            ((has("requires_reboot") | not) or (.requires_reboot == null) or (.requires_reboot | type == "boolean")) and
            ((has("requires_reinstall") | not) or (.requires_reinstall == null) or (.requires_reinstall | type == "boolean")) and
            ((has("reinstall_instructions") | not) or (.reinstall_instructions == null) or
                (.reinstall_instructions | valid_reinstall_instructions)) and
            ((.requires_reinstall != true) or (.reinstall_instructions | valid_reinstall_instructions))
        )' "$1" >/dev/null 2>&1 || return 1
    # JSON shape alone is insufficient: ver_cmp rejects non-canonical or
    # out-of-range components. Validate them here so check-self-update cannot
    # mistake a comparison failure for an up-to-date installation.
    _vsm_version=$("$JQ" -r '.version // ""' "$1" 2>/dev/null) || return 1
    valid_semver "$_vsm_version"
}

read_self_update_json() {
    _cur_ver=$(read_version)
    if [ -r "$SELF_UPDATE_STATUS" ] && "$JQ" -se 'length == 1 and (.[0] | type == "object")' "$SELF_UPDATE_STATUS" >/dev/null 2>&1; then
        "$JQ" -c --arg cur "$_cur_ver" '{
            current_version: $cur,
            available: (if (.available | type) == "boolean" then .available else false end),
            version: (if (.version | type) == "string" then .version else "" end),
            changelog: (if (.changelog | type) == "string" then .changelog else "" end),
            requires_reboot: (if (.requires_reboot | type) == "boolean" then .requires_reboot else false end),
            requires_reinstall: (if (.requires_reinstall | type) == "boolean" then .requires_reinstall else false end),
            reinstall_instructions: (if (.reinstall_instructions | type) == "string" then .reinstall_instructions else "" end),
            checked: (if (.checked | type) == "boolean" then .checked else false end),
            applied_version: (if (.applied_version | type) == "string" then .applied_version else "" end),
            error: (if (.error | type) == "string" then .error else "" end)
        }' "$SELF_UPDATE_STATUS"
    else
        "$JQ" -cn --arg cur "$_cur_ver" '{
            current_version: $cur,
            available: false,
            version: "",
            changelog: "",
            requires_reboot: false,
            requires_reinstall: false,
            reinstall_instructions: "",
            checked: false,
            applied_version: "",
            error: ""
        }'
    fi
}

save_self_update_status() {
    _su_cur=$1 _su_avail=$2 _su_ver=$3 _su_cl=$4 _su_reb=$5 _su_chk=$6 _su_app=$7 _su_err=$8
    _su_rei=${9:-false} _su_reinstall_instructions=${10:-}
    "$JQ" -cn \
        --arg cur "$_su_cur" \
        --argjson avail "$_su_avail" \
        --arg ver "$_su_ver" \
        --arg cl "$_su_cl" \
        --argjson reb "$_su_reb" \
        --argjson rei "$_su_rei" \
        --arg reinst "$_su_reinstall_instructions" \
        --argjson chk "$_su_chk" \
        --arg app "$_su_app" \
        --arg err "$_su_err" \
        '{
            current_version: $cur,
            available: $avail,
            version: $ver,
            changelog: $cl,
            requires_reboot: $reb,
            requires_reinstall: $rei,
            reinstall_instructions: $reinst,
            checked: $chk,
            applied_version: $app,
            error: $err
        }' > "$SELF_UPDATE_STATUS.$$" &&
        chmod 644 "$SELF_UPDATE_STATUS.$$" &&
        mv -f "$SELF_UPDATE_STATUS.$$" "$SELF_UPDATE_STATUS" &&
        cat "$SELF_UPDATE_STATUS"
}

check_self_update() {
    _cur_ver=$(read_version)
    _fw=$(firmware)
    _prev_app=''
    if [ -r "$SELF_UPDATE_STATUS" ]; then
        _prev_app=$("$JQ" -r 'if (.applied_version | type) == "string" then .applied_version else "" end' "$SELF_UPDATE_STATUS" 2>/dev/null || :)
    fi
    _su_murl=${SELF_UPDATE_URL:-}
    if ! printf '%s' "$_su_murl" | "$JQ" -Rse 'test("\\Ahttps://[^/?#]") and (test("[[:space:][:cntrl:]]") | not)' >/dev/null 2>&1; then
        save_self_update_status "$_cur_ver" false '' '' false false "$_prev_app" 'Invalid self-update URL.'
        return 1
    fi
    # Refuse before any fetch when no verification pin is provisioned.
    if [ -z "$(self_update_key_file)" ]; then
        save_self_update_status "$_cur_ver" false '' '' false false "$_prev_app" 'Self-update public key is not provisioned.'
        return 1
    fi
    _tmp_m=$STAGE_ROOT/self-update-manifest.$$
    rm -f "$_tmp_m" "${_tmp_m}.sig"
    if ! fetch "$_su_murl" "$_tmp_m" 1048576 30; then
        rm -f "$_tmp_m" "${_tmp_m}.sig"
        save_self_update_status "$_cur_ver" false '' '' false false "$_prev_app" 'Download failed.'
        return 1
    fi
    if ! validate_self_update_manifest "$_tmp_m"; then
        rm -f "$_tmp_m" "${_tmp_m}.sig"
        save_self_update_status "$_cur_ver" false '' '' false true "$_prev_app" 'Invalid self-update manifest.'
        return 1
    fi
    if ! verify_self_update_sig "$_tmp_m" "$_su_murl"; then
        rm -f "$_tmp_m" "${_tmp_m}.sig"
        save_self_update_status "$_cur_ver" false '' '' false true "$_prev_app" 'Self-update signature verification failed.'
        return 1
    fi
    if [ "$_fw" = unknown ] || ! "$JQ" -e --arg fw "$_fw" '.firmware | index($fw) != null' "$_tmp_m" >/dev/null 2>&1; then
        _mver=$("$JQ" -r '.version' "$_tmp_m")
        _mcl=$("$JQ" -r '.changelog // ""' "$_tmp_m")
        _mreb=$("$JQ" -r 'if .requires_reboot == true then "true" else "false" end' "$_tmp_m")
        rm -f "$_tmp_m"
        save_self_update_status "$_cur_ver" false "$_mver" "$_mcl" "$_mreb" true "$_prev_app" 'Self-update is incompatible with this firmware.'
        return 1
    fi
    _mver=$("$JQ" -r '.version' "$_tmp_m")
    _mcl=$("$JQ" -r '.changelog // ""' "$_tmp_m")
    _mreb=$("$JQ" -r 'if .requires_reboot == true then "true" else "false" end' "$_tmp_m")
    _mrei=$("$JQ" -r 'if .requires_reinstall == true then "true" else "false" end' "$_tmp_m")
    _mreinstall_instructions=$("$JQ" -r '.reinstall_instructions // ""' "$_tmp_m")
    rm -f "$_tmp_m"
    if ver_gt "$_mver" "$_cur_ver"; then
        if [ "$_mrei" = true ]; then
            _merr="Reinstall required for Nactopus $_mver: $_mreinstall_instructions Self-update was not applied; no installation files were changed."
            save_self_update_status "$_cur_ver" false "$_mver" "$_mcl" "$_mreb" true "$_prev_app" "$_merr" true "$_mreinstall_instructions"
            return 0
        fi
        save_self_update_status "$_cur_ver" true "$_mver" "$_mcl" "$_mreb" true "$_prev_app" ''
        return 0
    fi
    save_self_update_status "$_cur_ver" false "$_mver" "$_mcl" "$_mreb" true "$_prev_app" ''
    return 0
}

do_self_update() {
    _cur_ver=$(read_version)
    _fw=$(firmware)
    _prev_app=''
    if [ -r "$SELF_UPDATE_STATUS" ]; then
        _prev_app=$("$JQ" -r 'if (.applied_version | type) == "string" then .applied_version else "" end' "$SELF_UPDATE_STATUS" 2>/dev/null || :)
    fi
    _su_work=$STAGE_ROOT/self-update-$$
    _su_prev=$STAGE_ROOT/self-update-prev-$$
    _su_tmp_dst=''
    rm -rf "$_su_work" "$_su_prev"
    mkdir -p "$_su_work" || fail 'Cannot create self-update staging directory.'
    trap 'rm -f "$_su_tmp_dst"; rm -rf "$_su_work" "$_su_prev"' EXIT
    trap 'exit 1' HUP INT TERM

    _su_murl=${SELF_UPDATE_URL:-}
    if ! printf '%s' "$_su_murl" | "$JQ" -Rse 'test("\\Ahttps://[^/?#]") and (test("[[:space:][:cntrl:]]") | not)' >/dev/null 2>&1; then
        fail 'Invalid self-update URL.'
    fi
    # Refuse before any fetch or mutation when no verification pin exists.
    [ -n "$(self_update_key_file)" ] || fail 'Self-update public key is not provisioned.'

    write_progress downloading 10 'Checking self-update manifest...'
    fetch "$_su_murl" "$_su_work/manifest.json" 1048576 30 || fail 'Failed to download self-update manifest.'
    validate_self_update_manifest "$_su_work/manifest.json" || fail 'Invalid self-update manifest.'
    verify_self_update_sig "$_su_work/manifest.json" "$_su_murl" || fail 'Self-update signature verification failed.'
    if [ "$_fw" = unknown ] || ! "$JQ" -e --arg fw "$_fw" '.firmware | index($fw) != null' "$_su_work/manifest.json" >/dev/null 2>&1; then
        fail 'Self-update is incompatible with this firmware.'
    fi

    _mver=$("$JQ" -r '.version' "$_su_work/manifest.json")
    _murl=$("$JQ" -r '.url' "$_su_work/manifest.json")
    _msha=$("$JQ" -r '.sha256' "$_su_work/manifest.json")
    _mcl=$("$JQ" -r '.changelog // ""' "$_su_work/manifest.json")
    _mreb=$("$JQ" -r 'if .requires_reboot == true then "true" else "false" end' "$_su_work/manifest.json")
    _mrei=$("$JQ" -r 'if .requires_reinstall == true then "true" else "false" end' "$_su_work/manifest.json")
    _mreinstall_instructions=$("$JQ" -r '.reinstall_instructions // ""' "$_su_work/manifest.json")

    ver_gt "$_mver" "$_cur_ver" || fail 'Nactopus is already at the latest version.'
    if [ "$_mrei" = true ]; then
        _merr="Reinstall required for Nactopus $_mver: $_mreinstall_instructions Self-update was not applied; no installation files were changed."
        save_self_update_status "$_cur_ver" false "$_mver" "$_mcl" "$_mreb" true "$_prev_app" "$_merr" true "$_mreinstall_instructions" >/dev/null 2>&1 || :
        fail "$_merr"
    fi

    write_progress downloading 25 "Downloading Nactopus $_mver..."
    fetch "$_murl" "$_su_work/update.tar.gz" || fail 'Failed to download self-update archive.'

    write_progress verifying 45 'Verifying self-update archive...'
    _actual=$(sha256_file "$_su_work/update.tar.gz")
    [ "$_actual" = "$_msha" ] || fail 'Self-update archive SHA-256 mismatch.'

    _max_bytes=${NACTOPUS_MAX_ARCHIVE_BYTES:-33554432}
    case $_max_bytes in ''|*[!0-9]*) _max_bytes=33554432 ;; esac
    (gzip -dc "$_su_work/update.tar.gz" && : > "$_su_work/gzip-ok") |
        head -c "$((_max_bytes + 1))" > "$_su_work/update.tar" || fail 'Cannot expand self-update archive.'
    [ -f "$_su_work/gzip-ok" ] || fail 'Corrupt or oversized self-update archive.'
    _expanded=$(wc -c < "$_su_work/update.tar" | tr -d ' ')
    case $_expanded in ''|*[!0-9]*) fail 'Cannot determine expanded self-update size.' ;; esac
    [ "$_expanded" -le "$_max_bytes" ] 2>/dev/null || fail 'Self-update archive exceeds expanded size limit.'
    rm -f "$_su_work/update.tar.gz"

    tar -tf "$_su_work/update.tar" > "$_su_work/names" || fail 'Invalid self-update archive.'
    tar -tvf "$_su_work/update.tar" > "$_su_work/types" || fail 'Cannot inspect self-update archive.'

    _fcount=$(wc -l < "$_su_work/names" | tr -d ' ')
    [ "$_fcount" -le 512 ] 2>/dev/null || fail 'Self-update archive exceeds file count limit.'

    if grep "$(printf '\r')" "$_su_work/names" >/dev/null 2>&1; then
        fail 'Self-update archive path contains CR.'
    fi

    # Strict allowlist: reject system/*, pages/*, etc/sources.json, etc/nactopus.conf,
    # packages/*, config/*, state/*, REINSTALL_REQUIRED.txt (the legacy refusal guard),
    # and anything not explicitly permitted. Validation finishes before any swap.
    while IFS= read -r _name; do
        case $_name in *//*|*..*|*\\*) fail 'Unsafe self-update archive path.' ;; esac
        _name=${_name#./}
        _name=${_name%/}
        case $_name in
            ''|.|.*|*/.*) fail 'Unsafe self-update archive path.' ;;
            VERSION|ui|ui/*|daemon|daemon/nactopusd.sh|daemon/nactopus-pkg.sh|daemon/sources.sh|daemon/resolve.jq|etc|etc/ca-bundle.crt|bin|bin/curl|bin/jq) ;;
            *) fail "Disallowed self-update archive entry: $_name" ;;
        esac
    done < "$_su_work/names"

    sed 's|^\./||; s|/$||' "$_su_work/names" | LC_ALL=C sort > "$_su_work/names.sorted"
    if [ -n "$(uniq -d "$_su_work/names.sorted")" ]; then
        fail 'Self-update archive contains duplicate paths.'
    fi

    while IFS= read -r _line; do
        case $_line in
            *' -> '*|*' link to '*) fail 'Self-update archive contains a link.' ;;
            -*|d*) ;;
            *) fail 'Self-update archive contains a link or special file.' ;;
        esac
    done < "$_su_work/types"

    write_progress extracting 65 'Extracting self-update...'
    mkdir "$_su_work/content" || fail 'Cannot create self-update extraction directory.'
    tar -xf "$_su_work/update.tar" -C "$_su_work/content" || fail 'Self-update extraction failed.'
    rm -f "$_su_work/update.tar"

    # Verify VERSION file matches manifest version
    [ -f "$_su_work/content/VERSION" ] || fail 'Self-update archive missing VERSION file.'
    IFS= read -r _pkg_ver < "$_su_work/content/VERSION" || :
    _cr=$(printf '\r')
    _pkg_ver=${_pkg_ver%"$_cr"}
    [ "$_pkg_ver" = "$_mver" ] || fail 'Self-update VERSION does not match manifest version.'

    # Syntax-check updated daemon scripts and resolver before swapping anything
    for _shf in daemon/nactopusd.sh daemon/nactopus-pkg.sh daemon/sources.sh; do
        if [ -f "$_su_work/content/$_shf" ]; then
            sh -n "$_su_work/content/$_shf" || fail "Self-update script syntax check failed: $_shf"
        fi
    done
    if [ -f "$_su_work/content/daemon/resolve.jq" ]; then
        "$JQ" -n -f "$_su_work/content/daemon/resolve.jq" >/dev/null 2>&1 ||
            fail 'Self-update resolver syntax check failed: daemon/resolve.jq'
    fi

    # Build sorted list of regular files to install
    (cd "$_su_work/content" && find . -type f -print | sed 's|^\./||' | LC_ALL=C sort) > "$_su_work/files.list" || fail 'Cannot list self-update files.'

    write_progress installing 85 "Installing Nactopus $_mver..."
    mkdir -p "$_su_prev/files" || fail 'Cannot create RAM rollback directory.'
    : > "$_su_prev/overwritten.list"
    : > "$_su_prev/created.list"

    # Stage previous files in RAM
    while IFS= read -r _rel; do
        [ -n "$_rel" ] || continue
        if [ -e "$ROOT/$_rel" ] && [ ! -d "$ROOT/$_rel" ]; then
            _pdir=$_su_prev/files/$(dirname "$_rel")
            mkdir -p "$_pdir" && cp -p "$ROOT/$_rel" "$_su_prev/files/$_rel" || fail 'Failed to stage rollback copy in RAM.'
            printf '%s\n' "$_rel" >> "$_su_prev/overwritten.list"
        else
            printf '%s\n' "$_rel" >> "$_su_prev/created.list"
        fi
    done < "$_su_work/files.list"

    rollback_self_update() {
        _rb_err=$1
        while IFS= read -r _rrel; do
            [ -n "$_rrel" ] || continue
            rm -f "$ROOT/$_rrel" "$ROOT/$_rrel.new.$$" 2>/dev/null || :
        done < "$_su_prev/created.list"
        while IFS= read -r _rrel; do
            [ -n "$_rrel" ] || continue
            rm -f "$ROOT/$_rrel.new.$$" 2>/dev/null || :
            case $_rrel in
                daemon/*.sh|bin/*) _rmode=755 ;;
                *) _rmode=644 ;;
            esac
            if [ -f "$_su_prev/files/$_rrel" ]; then
                cp "$_su_prev/files/$_rrel" "$ROOT/$_rrel.rb.$$" 2>/dev/null &&
                    chmod "$_rmode" "$ROOT/$_rrel.rb.$$" 2>/dev/null &&
                    mv -f "$ROOT/$_rrel.rb.$$" "$ROOT/$_rrel" 2>/dev/null ||
                    rm -f "$ROOT/$_rrel.rb.$$" 2>/dev/null || :
            fi
        done < "$_su_prev/overwritten.list"
        rm -rf "$_su_prev" "$_su_work"
        save_self_update_status "$_cur_ver" true "$_mver" "$_mcl" "$_mreb" true "$_prev_app" "$_rb_err" >/dev/null 2>&1 || :
        fail "$_rb_err"
    }

    # Atomically swap files into $ROOT (copy to sibling .new.$$ then mv -f)
    while IFS= read -r _rel; do
        [ -n "$_rel" ] || continue
        _dst="$ROOT/$_rel"
        _dst_dir=$(dirname "$_dst")
        case $_rel in
            daemon/*.sh|bin/*) _mode=755 ;;
            *) _mode=644 ;;
        esac
        if [ -d "$_dst" ]; then
            rollback_self_update "Self-update failed: destination is a directory ($_rel)."
        fi
        mkdir -p "$_dst_dir" 2>/dev/null || rollback_self_update "Self-update failed: cannot create directory for $_rel."
        chmod 755 "$_dst_dir" 2>/dev/null || :
        _su_tmp_dst="$_dst.new.$$"
        if cp "$_su_work/content/$_rel" "$_su_tmp_dst" 2>/dev/null &&
            chmod "$_mode" "$_su_tmp_dst" 2>/dev/null &&
            mv -f "$_su_tmp_dst" "$_dst" 2>/dev/null; then
            _su_tmp_dst=''
        else
            rm -f "$_su_tmp_dst" 2>/dev/null || :
            _su_tmp_dst=''
            rollback_self_update "Self-update failed while installing $_rel; previous files restored."
        fi
    done < "$_su_work/files.list"

    rm -rf "$_su_prev" "$_su_work"
    save_self_update_status "$_mver" false '' "$_mcl" "$_mreb" true "$_mver" '' >/dev/null
    write_progress done 100 "Updated to Nactopus $_mver."
    "$JQ" -cn --arg v "$_mver" --argjson reb "$_mreb" '{ok:true,applied_version:$v,requires_reboot:$reb}'
}

ensure_media_dir() {
    mkdir -p "$MEDIA_DIR" && chmod 755 "$MEDIA_DIR" 2>/dev/null || fail 'Cannot create media cache directory.'
    if [ ! -r "$MEDIA_INDEX" ] || ! "$JQ" -se 'length == 1 and (.[0] | type == "object")' "$MEDIA_INDEX" >/dev/null 2>&1; then
        printf '{}\n' > "$MEDIA_INDEX.$$" && chmod 644 "$MEDIA_INDEX.$$" && mv -f "$MEDIA_INDEX.$$" "$MEDIA_INDEX" || fail 'Cannot initialize media index.'
    fi
}

valid_https_media_url() {
    printf '%s' "$1" | "$JQ" -Rse 'test("\\Ahttps://[^/?#]") and (test("[[:space:][:cntrl:]]") | not)' >/dev/null 2>&1
}

media_ext_from_url() {
    _u=${1%%\?*}
    _u=${_u%%\#*}
    _base=${_u##*/}
    _low=$(printf '%s' "$_base" | tr '[:upper:]' '[:lower:]')
    case $_low in
        *.png) printf '.png' ;;
        *.jpg) printf '.jpg' ;;
        *.jpeg) printf '.jpeg' ;;
        *.webp) printf '.webp' ;;
        *) printf '' ;;
    esac
}

media_ext_from_magic() {
    _f=$1
    _hex=''
    if has_cmd hexdump; then
        _hex=$(dd if="$_f" bs=1 count=12 2>/dev/null | hexdump -ve '1/1 "%02x"' 2>/dev/null) || :
    fi
    if [ -z "$_hex" ] && has_cmd od; then
        # Non-desktop BusyBox 1.21.1 od supports -v -b but not -A/-t.
        # Discard offsets and convert each three-digit octal byte to hex.
        _hex=$(dd if="$_f" bs=1 count=12 2>/dev/null | od -v -b 2>/dev/null |
            while read -r _od_offset _od_bytes; do
                for _od_byte in $_od_bytes; do
                    printf '%02x' "0$_od_byte"
                done
            done)
    fi
    case $_hex in
        89504e47*) printf '.png'; return 0 ;;
        ffd8ff*) printf '.jpg'; return 0 ;;
        52494646????????57454250*) printf '.webp'; return 0 ;;
    esac
    return 1
}

prune_media_cache() {
    ensure_media_dir
    _keep_list=$STAGE_ROOT/media-keep.$$
    _drop_list=$STAGE_ROOT/media-drop.$$
    : > "$_keep_list"
    : > "$_drop_list"
    "$JQ" -r 'to_entries[] | select((.value | type) == "object" and (.value.file | type) == "string") | "\(.value.at // 0)\t\(.key)\t\(.value.file)"' "$MEDIA_INDEX" |
        LC_ALL=C sort -n > "$_keep_list"
    _valid_list=$STAGE_ROOT/media-valid.$$
    : > "$_valid_list"
    while IFS='	' read -r _at _murl _mfile; do
        [ -n "$_murl" ] && [ -n "$_mfile" ] || continue
        case $_mfile in */*|*..*|.*) continue ;; esac
        if [ -f "$MEDIA_DIR/$_mfile" ]; then
            printf '%s\t%s\t%s\n' "$_at" "$_murl" "$_mfile" >> "$_valid_list"
        else
            printf '%s\n' "$_murl" >> "$_drop_list"
        fi
    done < "$_keep_list"
    _total=$(wc -l < "$_valid_list" | tr -d ' ')
    if [ "$_total" -gt "$MEDIA_MAX_FILES" ] 2>/dev/null; then
        _evict=$((_total - MEDIA_MAX_FILES))
        head -n "$_evict" "$_valid_list" | while IFS='	' read -r _at _murl _mfile; do
            rm -f "$MEDIA_DIR/$_mfile"
            printf '%s\n' "$_murl" >> "$_drop_list"
        done
    fi
    "$JQ" -R 'select(length > 0)' "$_drop_list" | "$JQ" -s '.' > "$STAGE_ROOT/media-drop.json.$$"
    "$JQ" --slurpfile drops "$STAGE_ROOT/media-drop.json.$$" 'reduce $drops[0][] as $k (.; del(.[$k]))' \
        "$MEDIA_INDEX" > "$MEDIA_INDEX.$$" &&
        chmod 644 "$MEDIA_INDEX.$$" &&
        mv -f "$MEDIA_INDEX.$$" "$MEDIA_INDEX"
    # Clean orphaned/untracked files and dead .tmp-* files in $MEDIA_DIR
    _tracked=$STAGE_ROOT/media-tracked.$$
    "$JQ" -r '.[] | .file // empty' "$MEDIA_INDEX" > "$_tracked" 2>/dev/null || : > "$_tracked"
    _idx_base=${MEDIA_INDEX##*/}
    for _entry in "$MEDIA_DIR"/* "$MEDIA_DIR"/.tmp-*; do
        [ -f "$_entry" ] || continue
        _base=${_entry##*/}
        [ "$_base" != "$_idx_base" ] || continue
        case $_base in
            .tmp-*)
                _tpid=${_base#.tmp-}
                case $_tpid in
                    ''|*[!0-9]*) rm -f "$_entry" ;;
                    *) kill -0 "$_tpid" 2>/dev/null || rm -f "$_entry" ;;
                esac
                continue ;;
        esac
        if ! grep -Fx "$_base" "$_tracked" >/dev/null 2>&1; then
            rm -f "$_entry"
        fi
    done
    rm -f "$_keep_list" "$_drop_list" "$_valid_list" "$_tracked" "$STAGE_ROOT/media-drop.json.$$"
}

read_media_cache_json() {
    if [ ! -r "$MEDIA_INDEX" ] || ! "$JQ" -se 'length == 1 and (.[0] | type == "object")' "$MEDIA_INDEX" >/dev/null 2>&1; then
        printf '{}'
        return 0
    fi
    _mc_rows=$RUN/media-cache-rows.$$
    : > "$_mc_rows"
    "$JQ" -r 'to_entries[] | select((.value | type) == "object" and (.value.file | type) == "string") | "\(.key)\t\(.value.file)"' "$MEDIA_INDEX" |
        while IFS='	' read -r _murl _mfile; do
            [ -n "$_murl" ] && [ -n "$_mfile" ] || continue
            case $_mfile in */*|*..*|.*) continue ;; esac
            [ -f "$MEDIA_DIR/$_mfile" ] || continue
            "$JQ" -cn --arg k "$_murl" --arg v "file://$MEDIA_DIR/$_mfile" '{key:$k,value:$v}' >> "$_mc_rows"
        done
    "$JQ" -cs 'from_entries' "$_mc_rows" 2>/dev/null || printf '{}'
    rm -f "$_mc_rows"
}

fetch_media_one() {
    _fm_url=$1
    valid_https_media_url "$_fm_url" || return 1
    ensure_media_dir
    _fm_hash=$(sha256_str "$_fm_url" | cut -c1-16)
    _fm_ext=$(media_ext_from_url "$_fm_url")
    _fm_tmp=$MEDIA_DIR/.tmp-$$
    rm -f "$_fm_tmp"
    if ! fetch "$_fm_url" "$_fm_tmp" "$MEDIA_MAX_BYTES" 30; then
        rm -f "$_fm_tmp"
        return 1
    fi
    if [ ! -f "$_fm_tmp" ]; then
        return 1
    fi
    _fm_size=$(wc -c < "$_fm_tmp" | tr -d ' ')
    case $_fm_size in ''|*[!0-9]*|0) rm -f "$_fm_tmp"; return 1 ;; esac
    if [ "$_fm_size" -gt "$MEDIA_MAX_BYTES" ] 2>/dev/null; then
        rm -f "$_fm_tmp"
        return 1
    fi
    _fm_ext=$(media_ext_from_magic "$_fm_tmp") || { rm -f "$_fm_tmp"; return 1; }
    _fm_file="${_fm_hash}${_fm_ext}"
    chmod 644 "$_fm_tmp" && mv -f "$_fm_tmp" "$MEDIA_DIR/$_fm_file" || { rm -f "$_fm_tmp"; return 1; }
    _fm_now=$(date +%s)
    "$JQ" --arg url "$_fm_url" --arg file "$_fm_file" --argjson now "$_fm_now" '
        ((map(.at // 0) | max) // 0) as $max_at |
        (if $now > $max_at then $now else ($max_at + 1) end) as $ts |
        .[$url] = {file:$file, url:$url, at:$ts}
    ' "$MEDIA_INDEX" > "$MEDIA_INDEX.$$" &&
        chmod 644 "$MEDIA_INDEX.$$" &&
        mv -f "$MEDIA_INDEX.$$" "$MEDIA_INDEX" || { rm -f "$MEDIA_INDEX.$$"; return 1; }
    prune_media_cache
    return 0
}

clear_media() {
    if [ -d "$MEDIA_DIR" ]; then
        rm -f "$MEDIA_DIR"/* "$MEDIA_DIR"/.tmp-* 2>/dev/null || :
    fi
    ensure_media_dir
    printf '{}\n' > "$MEDIA_INDEX.$$" && chmod 644 "$MEDIA_INDEX.$$" && mv -f "$MEDIA_INDEX.$$" "$MEDIA_INDEX"
}

read_queue_json() {
    if [ -r "$QUEUE_FILE" ] && "$JQ" -se 'length == 1 and (.[0] | type == "array")' "$QUEUE_FILE" >/dev/null 2>&1; then
        "$JQ" -c '.' "$QUEUE_FILE"
    else
        printf '[]'
    fi
}

status() {
    _fw=$(firmware)
    _online=false; [ ! -f "$RUN/online" ] || _online=$(cat "$RUN/online")
    case $_online in true|false) ;; *) _online=false;; esac
    _list=$RUN/installed.$$
    : > "$_list" || fail 'Cannot write status.'
    for _p in "$ROOT"/packages/*; do
        [ -d "$_p" ] || continue
        _id=${_p##*/}; valid_id "$_id" || continue
        _q=false; [ ! -e "$_p/QUARANTINED" ] || _q=true
        _enabled=true
        [ "$_q" = false ] && [ ! -e "$_p/DISABLED" ] && [ ! -e "$_p/INSTALLING" ] || _enabled=false
        "$JQ" -cn --arg id "$_id" --argjson enabled "$_enabled" '{id:$id,enabled:$enabled}' >> "$_list" || fail 'Cannot build status.'
    done
    "$JQ" -cn --arg fw "$_fw" --argjson online "$_online" --slurpfile packages "$_list" '{online:$online,firmware:$fw,installed:$packages}'
    rm -f "$_list"
}

# Build full state.json object (excluding busy_pkg, last_status, last_request).
valid_entrypoint_path() {
    case $1 in
        ''|*[!A-Za-z0-9._+/\\-]*) : ;;
    esac
    case $1 in payload/*.qml) ;; *) return 1 ;; esac
    case "/$1/" in *'//'*|*'/../'*|*'/./'*) return 1 ;; esac
    printf '%s' "$1" | "$JQ" -Rse 'test("^payload/([A-Za-z0-9._+-]+/)*[A-Za-z0-9._+-]+\\.qml\\z")' >/dev/null 2>&1
}

installed_entrypoint_ok() {
    _ieo_pkg=$1 _ieo_entry=$2
    [ -n "$_ieo_entry" ] || return 1
    valid_entrypoint_path "$_ieo_entry" || return 1
    [ -d "$_ieo_pkg" ] && [ ! -L "$_ieo_pkg" ] || return 1
    [ -d "$ROOT/packages" ] && [ ! -L "$ROOT/packages" ] || return 1
    _ieo_cur=$ROOT/packages
    _ieo_oldifs=${IFS-}
    _ieo_ifsset=${IFS+x}
    IFS=/
    _ieo_id=${_ieo_pkg##*/}
    for _ieo_comp in "$_ieo_id" $_ieo_entry; do
        [ -n "$_ieo_comp" ] || { IFS=$_ieo_oldifs; return 1; }
        _ieo_cur="$_ieo_cur/$_ieo_comp"
        if [ ! -e "$_ieo_cur" ] || [ -L "$_ieo_cur" ]; then
            if [ "$_ieo_ifsset" = x ]; then IFS=$_ieo_oldifs; else unset IFS; fi
            return 1
        fi
    done
    if [ "$_ieo_ifsset" = x ]; then IFS=$_ieo_oldifs; else unset IFS; fi
    [ -f "$_ieo_cur" ] && [ ! -L "$_ieo_cur" ]
}

snapshot() {
    if [ "${SOURCES_HELPER_LOADED:-0}" = 1 ]; then
        if sources_lock_acquire >/dev/null 2>&1; then
            trap 'sources_lock_release' EXIT HUP INT TERM
        fi
    fi
    _fw=$(firmware)
    _w=$(wave)
    _hw=$(hardware_json)
    _ver=$(read_version)
    _online=false; [ ! -f "$RUN/online" ] || _online=$(cat "$RUN/online")
    case $_online in true|false) ;; *) _online=false;; esac

    _r_avail=false; { [ -x "$ROOT/system/nactopus-rescue.sh" ] || [ -f "$ROOT/state/boot-count" ] || [ -f "$ROOT/state/rescue-available" ]; } && _r_avail=true
    _r_boot=0
    if [ -r "$ROOT/state/boot-count" ]; then
        IFS= read -r _bc < "$ROOT/state/boot-count" || :
        case $_bc in ''|*[!0-9]*) _r_boot=0;; *) _r_boot=$_bc;; esac
    fi
    _r_ov=false; [ -e "$ROOT/state/overlay-disabled" ] && _r_ov=true
    _r_tw=false; [ -e "$ROOT/state/tweaks-disabled" ] && _r_tw=true
    _r_bk='Disabled (minimal NAND)'
    _r_part=true; [ -e "$ROOT/state/partition-error" ] && _r_part=false

    _su_json=$(read_self_update_json)
    _su_avail=$(printf '%s' "$_su_json" | "$JQ" -r '.available')
    _su_ver=$(printf '%s' "$_su_json" | "$JQ" -r '.version')
    if [ "$_su_avail" = true ] && ! ver_gt "$_su_ver" "$_ver"; then
        _su_json=$(printf '%s' "$_su_json" | "$JQ" -c '.available = false')
    fi

    _checked_boot=false; [ -e "$BOOT_CHECKED_MARKER" ] && _checked_boot=true
    _dismissed=false; [ -e "$PROMPT_DISMISSED_MARKER" ] && _dismissed=true
    _queue_json=$(read_queue_json)
    _media_json=$(read_media_cache_json)
    _active_json='null'
    if [ -r "$PROGRESS_FILE" ] && "$JQ" -se 'length == 1 and (.[0] | type == "object")' "$PROGRESS_FILE" >/dev/null 2>&1; then
        _active_json=$(cat "$PROGRESS_FILE")
    fi

    ensure_sources_file
    _cat_file=$RUN/snap-cat.$$
    _sources_file=$RUN/snap-sources.$$
    merged_catalog > "$_cat_file" || return 1
    source_rows > "$_sources_file" || return 1

    _inst_file=$RUN/snap-inst.$$
    : > "$_inst_file" || return 1
    for _p in "$ROOT"/packages/*; do
        [ -d "$_p" ] || continue
        _id=${_p##*/}; valid_id "$_id" || continue
        _mf=$(manifest_file "$_p" 2>/dev/null) || continue
        _q=false; [ ! -e "$_p/QUARANTINED" ] || _q=true
        _enabled=true
        [ "$_q" = false ] && [ ! -e "$_p/DISABLED" ] && [ ! -e "$_p/INSTALLING" ] || _enabled=false
        _reboot=false; [ ! -e "$_p/REBOOT_PENDING" ] || _reboot=true
        _cfg=$ROOT/config/$_id.json
        _sv='{}'
        if [ -r "$_cfg" ] && "$JQ" -e 'type == "object"' "$_cfg" >/dev/null 2>&1; then
            _sv=$(cat "$_cfg")
        fi
        _cur_ver=$("$JQ" -r '.version // "0.0.0"' "$_mf" 2>/dev/null)
        _origin=$(installed_source "$_p") || return 1
        _origin_sid=$(printf '%s' "$_origin" | "$JQ" -r '.source_id // "official"' 2>/dev/null || printf 'official')
        _origin_allowed=false
        if "$JQ" -e --arg sid "$_origin_sid" 'any(.[]; .id == $sid and .enabled == true and .install_allowed == true and .stale != true and .key_changed != true and (.signature_status // "") != "invalid")' "$_sources_file" >/dev/null 2>&1; then
            _origin_allowed=true
        fi
        _cat_ver=''
        if [ "$_origin_allowed" = true ]; then
            _cat_ver=$("$JQ" -r --argjson origin "$_origin" --arg id "$_id" '.packages[] | select(.source_id==$origin.source_id and .id == $id and .example != true) | .version // empty' "$_cat_file" 2>/dev/null | head -n 1)
        fi
        _upd=false
        if [ "$_origin_allowed" = true ] && [ -n "$_cat_ver" ] && ver_gt "$_cat_ver" "$_cur_ver"; then
            _upd=true
        fi
        _icon_val=$("$JQ" -r '.icon // empty' "$_mf" 2>/dev/null)
        _icon_ov=''
        case $_icon_val in
            payload/*.png)
                if [ -r "$_p/$_icon_val" ]; then
                    _icon_ov="file://$ROOT/packages/$_id/$_icon_val"
                fi ;;
        esac
        _entry_val=$("$JQ" -r 'if (.entrypoint | type) == "string" then .entrypoint else empty end' "$_mf" 2>/dev/null)
        _entry_ok=false
        if [ -n "$_entry_val" ] && installed_entrypoint_ok "$_p" "$_entry_val"; then
            _entry_ok=true
        fi
        "$JQ" -c \
            --argjson enabled "$_enabled" \
            --argjson q "$_q" \
            --argjson reboot "$_reboot" \
            --argjson upd "$_upd" \
            --arg cat_ver "$_cat_ver" \
            --argjson sv "$_sv" \
            --arg icon_ov "$_icon_ov" \
            --argjson origin "$_origin" \
            --arg entry "$_entry_val" \
            --argjson entry_ok "$_entry_ok" '. + $origin + {installed:true, quarantined:$q, enabled:$enabled, reboot_needed:$reboot, update_available:$upd, latest_version:(if $upd and $cat_ver != "" then $cat_ver else .version end), settings_values:$sv, entrypoint:(if $entry == "" then null else $entry end), entrypoint_ok:$entry_ok} + (if $icon_ov != "" then {icon:$icon_ov} else {} end)' \
            "$_mf" >> "$_inst_file" 2>/dev/null || return 1
    done

    "$JQ" -n \
        --argjson online "$_online" \
        --arg ver "$_ver" \
        --arg repo "$INDEX_URL" \
        --arg wave "$_w" \
        --arg fw "$_fw" \
        --argjson hw "$_hw" \
        --argjson heartbeat "$(date +%s)" \
        --argjson r_avail "$_r_avail" \
        --argjson r_boot "$_r_boot" \
        --argjson r_ov "$_r_ov" \
        --argjson r_tw "$_r_tw" \
        --arg r_bk "$_r_bk" \
        --argjson r_part "$_r_part" \
        --argjson su "$_su_json" \
        --argjson checked_boot "$_checked_boot" \
        --argjson dismissed "$_dismissed" \
        --argjson queue "$_queue_json" \
        --argjson active_job "$_active_json" \
        --argjson media_cache "$_media_json" \
        --slurpfile sources "$_sources_file" --slurpfile cat "$_cat_file" \
        --slurpfile inst "$_inst_file" \
        '
        ($inst | map({(.id): .}) | add // {}) as $imap |
        ($sources[0] | map(. + {
            install_allowed: ((.install_allowed == true) and (.enabled == true) and
                              (.stale != true) and (.key_changed != true) and
                              ((.signature_status // "") != "invalid"))
        })) as $src_rows |
        ($src_rows | map({(.id): .}) | add // {}) as $smap |
        def compatibility:
            . as $pkg |
            [$inst[] | select(.id != $pkg.id) | . as $other |
                select((($pkg.conflicts // []) | index($other.id)) != null or
                       ((.conflicts // []) | index($pkg.id)) != null) | .id][0] as $conflict |
            (if .quarantined then "Package is quarantined"
             elif $fw == "unknown" or ((.firmware // []) | index($fw)) == null then "Incompatible firmware"
             elif (.hardware | length) > 0 and (.hardware | all(. as $tag | ($hw | index($tag)) == null)) then "Incompatible hardware"
             elif $conflict then "Conflicts with " + $conflict
             else "" end) as $reason |
            . + {compatible:($reason == ""), compat_reason:$reason};
        ($cat[0].packages | map(
            . as $c |
            ($smap[($c.source_id // "")] // {}) as $sr |
            (($sr.install_allowed == true) and ($sr.enabled == true) and
             ($sr.stale != true) and ($sr.key_changed != true) and
             ((($sr.signature_status // "") != "invalid"))) as $allowed |
            (($c | del(.install_allowed, .source_install_allowed, .source_verified,
                       .source_enabled, .source_stale, .source_key_changed)) + {
                install_allowed: $allowed,
                source_install_allowed: ($sr.install_allowed == true),
                source_verified: ($sr.verified == true),
                source_enabled: ($sr.enabled == true),
                source_stale: ($sr.stale == true),
                source_key_changed: ($sr.key_changed == true)
            }) as $cc |
            if $imap[$c.id].source_id == $c.source_id then
                $cc + {
                    installed: true, quarantined:$imap[$c.id].quarantined,
                    enabled: $imap[$c.id].enabled,
                    reboot_needed: $imap[$c.id].reboot_needed,
                    update_available: $imap[$c.id].update_available,
                    settings_values: $imap[$c.id].settings_values
                } + (if ($imap[$c.id].icon // "") != "" then {icon: $imap[$c.id].icon} else {} end)
            else
                $cc + {
                    installed: false, quarantined:false,
                    enabled: false,
                    reboot_needed: false,
                    update_available: false,
                    settings_values: {}
                }
            end
        )) as $enriched_cat |
        ([$inst[] | select(.update_available == true) | {
            id: .id,
            name: (.name // .id),
            from: (.version // "0.0.0"),
            to: (.latest_version // .version // "0.0.0")
        }]) as $pkg_updates |
        (($pkg_updates | length) + (if $su.available then 1 else 0 end)) as $total_updates |
        {
            online: $online,
            daemon_alive: true, heartbeat_ts:$heartbeat,
            nactopus_version: $ver,
            nand_minimal: true,
            repo_url: $repo,
            device: { wave: $wave, firmware: $fw, hardware: $hw },
            rescue: {
                available: $r_avail, backup_available: false,
                boot_count: $r_boot,
                overlay_disabled: $r_ov,
                tweaks_disabled: $r_tw,
                last_backup: $r_bk,
                partition_ok: $r_part
            },
            last_ack_id: "",
            active_job: $active_job,
            queue: $queue,
            self_update: $su,
            update_prompt: {
                pending: (($total_updates > 0) and ($dismissed | not)),
                dismissed: $dismissed,
                checked_this_boot: $checked_boot,
                self_update: {
                    available: $su.available,
                    version: $su.version,
                    changelog: $su.changelog,
                    requires_reinstall: $su.requires_reinstall,
                    reinstall_instructions: $su.reinstall_instructions,
                    error: $su.error
                },
                package_updates: $pkg_updates,
                total_count: $total_updates
            },
            media_cache: $media_cache,
            last_result: null,
            sources: $src_rows,
            catalog: ($enriched_cat | map(compatibility)),
            installed: ($inst | map(
                compatibility |
                . + {launchable: ((.compatible == true) and (.enabled == true) and
                    (.quarantined != true) and (.category == "app") and
                    (.entrypoint_ok == true) and ((.entrypoint | type) == "string"))} |
                del(.entrypoint_ok)
            ))
        }
        '
    _rc=$?
    rm -f "$_sources_file" "$_cat_file" "$_inst_file"
    return "$_rc"
}


# ---------------------------------------------------------------------------
# Transactions: plan/apply token store, resolver input, staging and rollback
# ---------------------------------------------------------------------------
PLAN_TOKEN_DIR=${NACTOPUS_PLAN_TOKEN_DIR:-$RUN/plan-tokens}
TX_MUTATION_LOCK=$RUN/mutation.lock
TX_MARKER=$ROOT/state/transaction-in-progress
TX_LOCK_HELD=0
TX_TOKEN_TTL=${NACTOPUS_PLAN_TOKEN_TTL:-300}
case $TX_TOKEN_TTL in ''|*[!0-9]*|0) TX_TOKEN_TTL=300;; esac

tx_utc_now() { iso_utc_now; }
tx_epoch() { date +%s; }

tx_random_token() {
    if has_cmd openssl; then
        _trt=$(openssl rand -hex 32 2>/dev/null || :)
        _trt=$(printf '%s' "$_trt" | tr 'A-F' 'a-f')
        case $_trt in *[!0-9a-f]*|'') ;; *) [ "${#_trt}" -ge 32 ] && { printf '%s' "$_trt"; return 0; };; esac
    fi
    if [ -r /dev/urandom ] && has_cmd od; then
        _trt=$(dd if=/dev/urandom bs=32 count=1 2>/dev/null | od -v -b 2>/dev/null |
            while read -r _trt_off _trt_bytes; do
                for _trt_b in $_trt_bytes; do printf '%02x' "0$_trt_b"; done
            done)
        case $_trt in *[!0-9a-f]*|'') ;; *) [ "${#_trt}" -ge 32 ] && { printf '%s' "$_trt"; return 0; };; esac
    fi
    _trt=$(sha256_str "$(date +%s) $$ $RANDOM $RUN" | tr 'A-F' 'a-f')
    printf '%s' "$_trt"
}

tx_lock_acquire() {
    [ "$TX_LOCK_HELD" = 1 ] && return 0
    mkdir -p "$RUN" || return 1
    [ ! -L "$TX_MUTATION_LOCK" ] || return 1
    _tl_waits=0
    while ! mkdir "$TX_MUTATION_LOCK" 2>/dev/null; do
        if [ -f "$TX_MUTATION_LOCK/pid" ] && [ ! -L "$TX_MUTATION_LOCK/pid" ]; then
            _tl_pid=$(cat "$TX_MUTATION_LOCK/pid" 2>/dev/null || :)
            case $_tl_pid in
                ''|*[!0-9]*) ;;
                *) if ! kill -0 "$_tl_pid" 2>/dev/null; then rm -rf "$TX_MUTATION_LOCK"; continue; fi ;;
            esac
        fi
        _tl_waits=$((_tl_waits + 1))
        [ "$_tl_waits" -lt 100 ] || return 1
        sleep 0.1 2>/dev/null || sleep 1
    done
    printf '%s\n' "$$" > "$TX_MUTATION_LOCK/pid" 2>/dev/null || {
        rmdir "$TX_MUTATION_LOCK" 2>/dev/null || :; return 1; }
    TX_LOCK_HELD=1
    return 0
}

tx_lock_release() {
    [ "$TX_LOCK_HELD" = 1 ] || return 0
    if [ "$(cat "$TX_MUTATION_LOCK/pid" 2>/dev/null || :)" = "$$" ]; then
        rm -rf "$TX_MUTATION_LOCK"
    fi
    TX_LOCK_HELD=0
    return 0
}

tx_ensure_token_dir() {
    mkdir -p "$PLAN_TOKEN_DIR" || return 1
    [ ! -L "$PLAN_TOKEN_DIR" ] || return 1
    chmod 700 "$PLAN_TOKEN_DIR" 2>/dev/null || :
}

tx_emit_result() {
    _te_ok=$1 _te_code=$2 _te_msg=$3 _te_data=${4:-'{}'}
    "$JQ" -cn --argjson ok "$_te_ok" --arg code "$_te_code" \
        --arg message "$_te_msg" --argjson data "$_te_data" \
        '{ok:$ok,code:$code,message:$message,data:$data}'
}

# QML component caches are keyed by URL, including URLs of relative imports.
# Launch from an immutable, content-addressed RAM mirror so an update changes
# the base URL of the whole import graph. Leases share identical generations
# instead of creating a fresh cache entry for every launch.
launch_valid_token() {
    [ -n "$1" ] && [ "${#1}" -le 80 ] 2>/dev/null || return 1
    case $1 in *[!A-Za-z0-9-]*) return 1 ;; esac
}

launch_valid_digest() {
    [ "${#1}" -eq 64 ] 2>/dev/null || return 1
    case $1 in *[!0-9a-f]*) return 1 ;; esac
}

launch_remove_tree() { # read-only mirror cleanup also works for non-root tests
    [ -n "$1" ] || return 0
    if [ -L "$1" ]; then
        rm -f "$1"
    else
        chmod -R u+w "$1" 2>/dev/null || :
        rm -rf "$1"
    fi
}

launch_tree_safe() { # package directory; never follows links
    _lts_root=$1
    [ -d "$_lts_root" ] && [ ! -L "$_lts_root" ] || return 1
    if find "$_lts_root" ! -type d ! -type f -print 2>/dev/null | grep . >/dev/null 2>&1; then
        return 1
    fi
    _lts_cr=$(printf '\r')
    _lts_nl='
'
    if find "$_lts_root" \( -name "*$_lts_cr*" -o -name "*$_lts_nl*" \) -print 2>/dev/null | grep . >/dev/null 2>&1; then
        return 1
    fi
    (cd "$_lts_root" && find . -print) 2>/dev/null | while IFS= read -r _lts_path; do
        _lts_rel=${_lts_path#./}
        [ "$_lts_rel" = "." ] && continue
        [ "$_lts_rel" != "$_lts_path" ] || exit 1
        case $_lts_rel in *..*|*\\*|/*|*//*) exit 1 ;; esac
        case "/$_lts_rel/" in *'/./'*|*'/../'*) exit 1 ;; esac
    done
}

# Validate the installed app and measure the actual bytes, not catalog claims.
# Sets LAUNCH_TREE_BYTES/FILES, LAUNCH_ENTRYPOINT, LAUNCH_PAYLOAD_SHA256,
# LAUNCH_MANIFEST_SHA256 and LAUNCH_GENERATION on success.
launch_measure_package() {
    _lmp_root=$1 _lmp_id=$2
    LAUNCH_TREE_BYTES=0 LAUNCH_TREE_FILES=0 LAUNCH_ENTRYPOINT=''
    LAUNCH_PAYLOAD_SHA256='' LAUNCH_MANIFEST_SHA256='' LAUNCH_GENERATION=''
    valid_id "$_lmp_id" || return 1
    [ -d "$ROOT/packages" ] && [ ! -L "$ROOT/packages" ] || return 1
    [ -d "$_lmp_root" ] && [ ! -L "$_lmp_root" ] || return 1
    [ ! -e "$ROOT/state/tweaks-disabled" ] || return 1
    [ ! -e "$_lmp_root/DISABLED" ] && [ ! -e "$_lmp_root/QUARANTINED" ] &&
        [ ! -e "$_lmp_root/INSTALLING" ] || return 1
    _lmp_mf=$(manifest_file "$_lmp_root" 2>/dev/null) || return 1
    [ -f "$_lmp_mf" ] && [ ! -L "$_lmp_mf" ] || return 1
    "$JQ" -e 'type == "object" and .category == "app"' "$_lmp_mf" >/dev/null 2>&1 || return 1
    _lmp_entry=$("$JQ" -r 'if (.entrypoint | type) == "string" then .entrypoint else empty end' "$_lmp_mf" 2>/dev/null)
    valid_entrypoint_path "$_lmp_entry" || return 1
    installed_entrypoint_ok "$_lmp_root" "$_lmp_entry" || return 1
    _lmp_fw=$(firmware)
    _lmp_hw=$(hardware_json)
    "$JQ" -e --arg fw "$_lmp_fw" --argjson hw "$_lmp_hw" '
        def firmware_ok($tags; $fw):
            if ($tags | type) != "array" then false
            elif ($tags | length) == 0 then true
            elif $fw == "unknown" or $fw == "Unknown" then false
            else ($tags | index($fw)) != null end;
        def hardware_ok($tags; $hw):
            if ($tags | type) != "array" then false
            elif ($tags | length) == 0 then true
            else any($tags[]; . as $tag | ($hw | index($tag)) != null) end;
        firmware_ok(.firmware // []; $fw) and hardware_ok(.hardware // []; $hw)
    ' "$_lmp_mf" >/dev/null 2>&1 || return 1
    for _lmp_other in "$ROOT"/packages/*; do
        [ "$_lmp_other" != "$_lmp_root" ] || continue
        [ -d "$_lmp_other" ] && [ ! -L "$_lmp_other" ] || continue
        _lmp_other_id=${_lmp_other##*/}
        valid_id "$_lmp_other_id" || continue
        if "$JQ" -e --arg other "$_lmp_other_id" '((.conflicts // []) | index($other)) != null' "$_lmp_mf" >/dev/null 2>&1; then
            return 1
        fi
        _lmp_other_mf=$(manifest_file "$_lmp_other" 2>/dev/null) || continue
        if "$JQ" -e --arg id "$_lmp_id" '((.conflicts // []) | index($id)) != null' "$_lmp_other_mf" >/dev/null 2>&1; then
            return 1
        fi
    done
    launch_tree_safe "$_lmp_root" || return 1
    _lmp_files=$(find "$_lmp_root" -type f -print 2>/dev/null | wc -l | tr -d ' ')
    case $_lmp_files in ''|*[!0-9]*) return 1 ;; esac
    [ "$_lmp_files" -le 512 ] 2>/dev/null || return 1
    _lmp_kb=$(du -sk "$_lmp_root" 2>/dev/null | awk '{print $1}')
    case $_lmp_kb in ''|*[!0-9]*) return 1 ;; esac
    _lmp_bytes=$((_lmp_kb * 1024))
    _lmp_max=${NACTOPUS_MAX_ARCHIVE_BYTES:-33554432}
    case $_lmp_max in ''|*[!0-9]*) _lmp_max=33554432 ;; esac
    [ "$_lmp_bytes" -le "$_lmp_max" ] 2>/dev/null || return 1
    [ "$_lmp_bytes" -le "$LAUNCH_MAX_BYTES" ] 2>/dev/null || return 1
    _lmp_payload=$(compute_payload_sha256 "$_lmp_root") || return 1
    _lmp_manifest=$(sha256_file "$_lmp_mf") || return 1
    _lmp_tree=$(compute_launch_tree_sha256 "$_lmp_root") || return 1
    launch_valid_digest "$_lmp_payload" && launch_valid_digest "$_lmp_manifest" &&
        launch_valid_digest "$_lmp_tree" || return 1
    _lmp_generation=$(sha256_str "$_lmp_tree|$_lmp_manifest|$_lmp_entry") || return 1
    launch_valid_digest "$_lmp_generation" || return 1
    LAUNCH_TREE_BYTES=$_lmp_bytes LAUNCH_TREE_FILES=$_lmp_files
    LAUNCH_ENTRYPOINT=$_lmp_entry LAUNCH_PAYLOAD_SHA256=$_lmp_payload
    LAUNCH_MANIFEST_SHA256=$_lmp_manifest LAUNCH_GENERATION=$_lmp_generation
    return 0
}

launch_lease_count_for() { # id generation
    _llc_id=$1 _llc_generation=$2 _llc_count=0
    for _llc_dir in "$LAUNCH_LEASE_ROOT"/*; do
        [ -d "$_llc_dir" ] && [ ! -L "$_llc_dir" ] || continue
        [ -f "$_llc_dir/lease.json" ] && [ ! -L "$_llc_dir/lease.json" ] || continue
        if "$JQ" -e --arg id "$_llc_id" --arg generation "$_llc_generation" \
            '.package == $id and .generation == $generation' "$_llc_dir/lease.json" >/dev/null 2>&1; then
            _llc_count=$((_llc_count + 1))
        fi
    done
    printf '%s' "$_llc_count"
}

# Called with the mutation lock held. Heartbeats use atomic rename and need no
# lock; removing a lease directory therefore cannot be undone by a late heartbeat.
launch_prune_locked() {
    _lpl_now=$(date +%s)
    case $_lpl_now in ''|*[!0-9]*) _lpl_now=0 ;; esac
    for _lpl_lease in "$LAUNCH_LEASE_ROOT"/*; do
        [ -d "$_lpl_lease" ] && [ ! -L "$_lpl_lease" ] || continue
        _lpl_token=${_lpl_lease##*/}
        launch_valid_token "$_lpl_token" || continue
        _lpl_created=$("$JQ" -r '.created // 0' "$_lpl_lease/lease.json" 2>/dev/null || printf '0')
        case $_lpl_created in ''|*[!0-9]*) _lpl_created=0 ;; esac
        _lpl_heartbeat=$(cat "$_lpl_lease/heartbeat" 2>/dev/null || printf '%s' "$_lpl_created")
        case $_lpl_heartbeat in ''|*[!0-9]*) _lpl_heartbeat=0 ;; esac
        if [ $((_lpl_now - _lpl_heartbeat)) -gt "$LAUNCH_LEASE_TTL" ] 2>/dev/null; then
            launch_remove_tree "$_lpl_lease"
            rm -f "$LAUNCH_RESULT_ROOT/$_lpl_token.json"
        fi
    done
    for _lpl_mirror in "$LAUNCH_ROOT"/*; do
        [ -e "$_lpl_mirror" ] || [ -L "$_lpl_mirror" ] || continue
        _lpl_name=${_lpl_mirror##*/}
        _lpl_id=${_lpl_name%%-*}
        _lpl_generation=${_lpl_name#*-}
        valid_id "$_lpl_id" && launch_valid_digest "$_lpl_generation" || continue
        if [ "$(launch_lease_count_for "$_lpl_id" "$_lpl_generation")" -eq 0 ] 2>/dev/null; then
            launch_remove_tree "$_lpl_mirror"
        fi
    done
    for _lpl_staging in "$LAUNCH_ROOT"/.staging-* "$LAUNCH_LEASE_ROOT"/.staging-*; do
        [ -e "$_lpl_staging" ] || [ -L "$_lpl_staging" ] || continue
        launch_remove_tree "$_lpl_staging"
    done
    for _lpl_result in "$LAUNCH_RESULT_ROOT"/*.json; do
        [ -f "$_lpl_result" ] && [ ! -L "$_lpl_result" ] || continue
        _lpl_token=${_lpl_result##*/}; _lpl_token=${_lpl_token%.json}
        launch_valid_token "$_lpl_token" || continue
        [ ! -d "$LAUNCH_LEASE_ROOT/$_lpl_token" ] || continue
        _lpl_created=$("$JQ" -r '.created // 0' "$_lpl_result" 2>/dev/null || printf '0')
        case $_lpl_created in ''|*[!0-9]*) _lpl_created=0 ;; esac
        if [ $((_lpl_now - _lpl_created)) -gt "$LAUNCH_LEASE_TTL" ] 2>/dev/null; then
            rm -f "$_lpl_result"
        fi
    done
}

launch_usage() {
    LAUNCH_USED_BYTES=0 LAUNCH_USED_MIRRORS=0 LAUNCH_USED_LEASES=0
    for _lu_mirror in "$LAUNCH_ROOT"/*; do
        [ -e "$_lu_mirror" ] || [ -L "$_lu_mirror" ] || continue
        _lu_kb=$(du -sk "$_lu_mirror" 2>/dev/null | awk '{print $1}')
        case $_lu_kb in ''|*[!0-9]*) _lu_kb=0 ;; esac
        LAUNCH_USED_BYTES=$((LAUNCH_USED_BYTES + _lu_kb * 1024))
        LAUNCH_USED_MIRRORS=$((LAUNCH_USED_MIRRORS + 1))
    done
    for _lu_lease in "$LAUNCH_LEASE_ROOT"/*; do
        [ -d "$_lu_lease" ] && [ ! -L "$_lu_lease" ] || continue
        LAUNCH_USED_LEASES=$((LAUNCH_USED_LEASES + 1))
    done
}

launch_mirror_valid() { # mirror root id generation entry payload manifest
    _lmv_mirror=$1 _lmv_id=$2 _lmv_generation=$3 _lmv_entry=$4
    _lmv_payload=$5 _lmv_manifest=$6
    [ -d "$_lmv_mirror" ] && [ ! -L "$_lmv_mirror" ] || return 1
    [ -f "$_lmv_mirror/mirror.json" ] && [ ! -L "$_lmv_mirror/mirror.json" ] || return 1
    "$JQ" -e --arg id "$_lmv_id" --arg generation "$_lmv_generation" \
        --arg entrypoint "$_lmv_entry" --arg payload "$_lmv_payload" --arg manifest "$_lmv_manifest" \
        '.schema_version == 1 and .package == $id and .generation == $generation and
         .entrypoint == $entrypoint and .payload_sha256 == $payload and .manifest_sha256 == $manifest' \
        "$_lmv_mirror/mirror.json" >/dev/null 2>&1 || return 1
    _lmv_pkg=$_lmv_mirror/package/$_lmv_id
    launch_tree_safe "$_lmv_pkg" || return 1
    valid_entrypoint_path "$_lmv_entry" || return 1
    [ -f "$_lmv_pkg/$_lmv_entry" ] && [ ! -L "$_lmv_pkg/$_lmv_entry" ] || return 1
    _lmv_mf=$(manifest_file "$_lmv_pkg" 2>/dev/null) || return 1
    [ "$("$JQ" -r '.entrypoint // empty' "$_lmv_mf" 2>/dev/null)" = "$_lmv_entry" ] || return 1
    [ "$(compute_payload_sha256 "$_lmv_pkg")" = "$_lmv_payload" ] || return 1
    [ "$(sha256_file "$_lmv_mf")" = "$_lmv_manifest" ] || return 1
    _lmv_tree=$(compute_launch_tree_sha256 "$_lmv_pkg") || return 1
    [ "$(sha256_str "$_lmv_tree|$_lmv_manifest|$_lmv_entry")" = "$_lmv_generation" ] || return 1
}

launch_prepare_cleanup() {
    [ -z "${LAUNCH_STAGING:-}" ] || launch_remove_tree "$LAUNCH_STAGING" 2>/dev/null || :
    [ -z "${LAUNCH_LEASE_STAGING:-}" ] || launch_remove_tree "$LAUNCH_LEASE_STAGING" 2>/dev/null || :
    tx_lock_release
}

launch_prepare_fail() { # code message
    launch_prune_locked
    launch_prepare_cleanup
    trap - EXIT HUP INT TERM
    tx_emit_result false "$1" "$2" '{}'
    return 0
}

cmd_prepare_launch() { # opaque lease token, installed package id
    _cpl_token=$1 _cpl_id=$2
    LAUNCH_STAGING='' LAUNCH_LEASE_STAGING=''
    if ! launch_valid_token "$_cpl_token" || ! valid_id "$_cpl_id"; then
        tx_emit_result false invalid_input 'Invalid launch token or package ID.' '{}'
        return 1
    fi
    if [ -e "$LAUNCH_LEASE_ROOT/$_cpl_token" ]; then
        tx_emit_result false duplicate_launch 'Launch token is already in use.' '{}'
        return 1
    fi
    tx_lock_acquire || {
        tx_emit_result false busy 'Another package operation is in progress; try launching again.' '{}'
        return 1
    }
    trap 'launch_prepare_cleanup' EXIT
    trap 'exit 1' HUP INT TERM
    launch_prune_locked
    if [ -e "$LAUNCH_LEASE_ROOT/$_cpl_token" ]; then
        launch_prepare_fail duplicate_launch 'Launch token is already in use.'
        return 1
    fi
    _cpl_src=$ROOT/packages/$_cpl_id
    if ! launch_measure_package "$_cpl_src" "$_cpl_id"; then
        launch_prepare_fail invalid_package 'App is not launchable or its installed files are unsafe.'
        return 1
    fi
    _cpl_generation=$LAUNCH_GENERATION _cpl_entry=$LAUNCH_ENTRYPOINT
    _cpl_payload=$LAUNCH_PAYLOAD_SHA256 _cpl_manifest=$LAUNCH_MANIFEST_SHA256
    _cpl_bytes=$LAUNCH_TREE_BYTES
    _cpl_name=$_cpl_id-$_cpl_generation
    _cpl_mirror=$LAUNCH_ROOT/$_cpl_name
    launch_usage
    if [ "$LAUNCH_USED_LEASES" -ge "$LAUNCH_MAX_LEASES" ] 2>/dev/null; then
        launch_prepare_fail insufficient_space 'Too many active app launches; close an app and try again.'
        return 1
    fi
    if [ -e "$_cpl_mirror" ] || [ -L "$_cpl_mirror" ]; then
        if ! launch_mirror_valid "$_cpl_mirror" "$_cpl_id" "$_cpl_generation" "$_cpl_entry" "$_cpl_payload" "$_cpl_manifest"; then
            launch_prepare_fail launch_cache_invalid 'The RAM launch mirror is invalid; close the app and retry.'
            return 1
        fi
    else
        if [ "$LAUNCH_USED_MIRRORS" -ge "$LAUNCH_MAX_MIRRORS" ] 2>/dev/null ||
            [ $((LAUNCH_USED_BYTES + _cpl_bytes)) -gt "$LAUNCH_MAX_BYTES" ] 2>/dev/null; then
            launch_prepare_fail insufficient_space 'Insufficient RAM launch budget; close an app and try again.'
            return 1
        fi
        LAUNCH_STAGING=$LAUNCH_ROOT/.staging-$_cpl_token-$$
        launch_remove_tree "$LAUNCH_STAGING"
        if ! mkdir -p "$LAUNCH_STAGING/package" ||
            ! cp -Rp "$_cpl_src" "$LAUNCH_STAGING/package/$_cpl_id"; then
            launch_prepare_fail internal_error 'Cannot copy the app into the RAM launch mirror.'
            return 1
        fi
        "$JQ" -cn --arg id "$_cpl_id" --arg generation "$_cpl_generation" \
            --arg entrypoint "$_cpl_entry" --arg payload "$_cpl_payload" --arg manifest "$_cpl_manifest" \
            --argjson bytes "$_cpl_bytes" --argjson created "$(date +%s)" \
            '{schema_version:1,package:$id,generation:$generation,entrypoint:$entrypoint,
              payload_sha256:$payload,manifest_sha256:$manifest,bytes:$bytes,created:$created}' \
            > "$LAUNCH_STAGING/mirror.json" 2>/dev/null || {
            launch_prepare_fail internal_error 'Cannot record RAM launch mirror metadata.'
            return 1
        }
        if ! launch_mirror_valid "$LAUNCH_STAGING" "$_cpl_id" "$_cpl_generation" "$_cpl_entry" "$_cpl_payload" "$_cpl_manifest"; then
            launch_prepare_fail launch_cache_invalid 'The copied app failed launch mirror verification.'
            return 1
        fi
        chmod -R a-w "$LAUNCH_STAGING" 2>/dev/null || :
        chmod -R a+rX "$LAUNCH_STAGING" 2>/dev/null || :
        if ! mv "$LAUNCH_STAGING" "$_cpl_mirror"; then
            launch_prepare_fail internal_error 'Cannot publish the RAM launch mirror.'
            return 1
        fi
        LAUNCH_STAGING=''
    fi
    LAUNCH_LEASE_STAGING=$LAUNCH_LEASE_ROOT/.staging-$_cpl_token-$$
    launch_remove_tree "$LAUNCH_LEASE_STAGING"
    if ! mkdir -p "$LAUNCH_LEASE_STAGING" ||
        ! "$JQ" -cn --arg token "$_cpl_token" --arg id "$_cpl_id" --arg generation "$_cpl_generation" \
            --argjson created "$(date +%s)" \
            '{schema_version:1,token:$token,package:$id,generation:$generation,created:$created}' \
            > "$LAUNCH_LEASE_STAGING/lease.json" 2>/dev/null ||
        ! printf '%s\n' "$(date +%s)" > "$LAUNCH_LEASE_STAGING/heartbeat"; then
        launch_prepare_fail internal_error 'Cannot create the app launch lease.'
        return 1
    fi
    chmod 755 "$LAUNCH_LEASE_STAGING" 2>/dev/null || :
    chmod 644 "$LAUNCH_LEASE_STAGING/lease.json" "$LAUNCH_LEASE_STAGING/heartbeat" 2>/dev/null || :
    if ! mv "$LAUNCH_LEASE_STAGING" "$LAUNCH_LEASE_ROOT/$_cpl_token"; then
        launch_prepare_fail internal_error 'Cannot publish the app launch lease.'
        return 1
    fi
    LAUNCH_LEASE_STAGING=''
    _cpl_url=file://$_cpl_mirror/package/$_cpl_id/$_cpl_entry
    _cpl_data=$("$JQ" -cn --arg token "$_cpl_token" --arg id "$_cpl_id" \
        --arg entrypoint "$_cpl_entry" --arg payload "$_cpl_payload" --arg manifest "$_cpl_manifest" \
        --arg generation "$_cpl_generation" --argjson bytes "$_cpl_bytes" --arg url "$_cpl_url" \
        '{token:$token,package:$id,entrypoint:$entrypoint,payload_sha256:$payload,
          manifest_sha256:$manifest,generation:$generation,bytes:$bytes,url:$url}')
    launch_prepare_cleanup
    trap - EXIT HUP INT TERM
    tx_emit_result true ok '' "$_cpl_data"
    return 0
}

cmd_release_launch() { # opaque lease token; idempotent
    _crl_token=$1
    if ! launch_valid_token "$_crl_token"; then
        tx_emit_result false invalid_input 'Invalid launch token.' '{}'
        return 1
    fi
    tx_lock_acquire || {
        tx_emit_result false busy 'Another package operation is in progress; launch cleanup will be retried.' '{}'
        return 1
    }
    trap 'tx_lock_release' EXIT
    trap 'exit 1' HUP INT TERM
    _crl_lease=$LAUNCH_LEASE_ROOT/$_crl_token
    if [ -d "$_crl_lease" ] && [ ! -L "$_crl_lease" ]; then
        _crl_id=$("$JQ" -r '.package // empty' "$_crl_lease/lease.json" 2>/dev/null || :)
        _crl_generation=$("$JQ" -r '.generation // empty' "$_crl_lease/lease.json" 2>/dev/null || :)
        launch_remove_tree "$_crl_lease"
        if valid_id "$_crl_id" && launch_valid_digest "$_crl_generation" &&
            [ "$(launch_lease_count_for "$_crl_id" "$_crl_generation")" -eq 0 ] 2>/dev/null; then
            launch_remove_tree "$LAUNCH_ROOT/$_crl_id-$_crl_generation"
        fi
    fi
    rm -f "$LAUNCH_RESULT_ROOT/$_crl_token.json"
    launch_prune_locked
    tx_lock_release
    trap - EXIT HUP INT TERM
    tx_emit_result true ok '' '{}'
    return 0
}

cmd_heartbeat_launch() { # opaque lease token; deliberately lock-free
    _chl_token=$1
    if ! launch_valid_token "$_chl_token"; then
        tx_emit_result false invalid_input 'Invalid launch token.' '{}'
        return 1
    fi
    _chl_lease=$LAUNCH_LEASE_ROOT/$_chl_token
    if [ ! -d "$_chl_lease" ] || [ -L "$_chl_lease" ] ||
        [ ! -f "$_chl_lease/lease.json" ] || [ -L "$_chl_lease/lease.json" ]; then
        tx_emit_result false stale_lease 'App launch lease is no longer active.' '{}'
        return 1
    fi
    if ! printf '%s\n' "$(date +%s)" > "$_chl_lease/heartbeat.tmp.$$" 2>/dev/null ||
        ! chmod 644 "$_chl_lease/heartbeat.tmp.$$" 2>/dev/null ||
        ! mv -f "$_chl_lease/heartbeat.tmp.$$" "$_chl_lease/heartbeat" 2>/dev/null; then
        rm -f "$_chl_lease/heartbeat.tmp.$$"
        tx_emit_result false stale_lease 'App launch lease is no longer active.' '{}'
        return 1
    fi
    tx_emit_result true ok '' '{}'
    return 0
}

cmd_prune_launch() {
    tx_lock_acquire || {
        tx_emit_result false busy 'Another package operation is in progress.' '{}'
        return 1
    }
    trap 'tx_lock_release' EXIT
    trap 'exit 1' HUP INT TERM
    launch_prune_locked
    tx_lock_release
    trap - EXIT HUP INT TERM
    tx_emit_result true ok '' '{}'
    return 0
}

tx_sha_opt() {
    [ -r "$1" ] || { printf 'none'; return 0; }
    _tso=$(sha256_file "$1" 2>/dev/null) || { printf 'unreadable'; return 0; }
    printf '%s' "$_tso"
}

tx_state_digest() {
    _tsd_list=$RUN/tx-digest.$$.list
    : > "$_tsd_list" || return 1
    printf 'boot %s\n' "$(current_boot_id)" >> "$_tsd_list"
    printf 'manager %s\n' "$NACTOPUS_VERSION" >> "$_tsd_list"
    printf 'firmware %s\n' "$(firmware)" >> "$_tsd_list"
    printf 'hardware %s\n' "$(hardware_json)" >> "$_tsd_list"
    ensure_sources_file >/dev/null 2>&1 || :
    _tsd_rows=$RUN/tx-digest.$$.rows
    if source_rows > "$_tsd_rows" 2>/dev/null && "$JQ" -e 'type == "array"' "$_tsd_rows" >/dev/null 2>&1; then
        "$JQ" -r 'sort_by(.id)[] | [ .id, (.url // ""), (if .official == true then "1" else "0" end), (if .enabled == true then "1" else "0" end), (if .verified == true then "1" else "0" end), (if .stale == true then "1" else "0" end), (.status // ""), (if .browse_only == true then "1" else "0" end), (.fingerprint // ""), (if .install_allowed == true then "1" else "0" end), (if .key_changed == true then "1" else "0" end), (.signature_status // "") ] | @tsv' "$_tsd_rows" > "$RUN/tx-digest.$$.src" 2>/dev/null || : > "$RUN/tx-digest.$$.src"
        while IFS='	' read -r _tsd_sid _tsd_url _tsd_off _tsd_en _tsd_ver _tsd_stale _tsd_status _tsd_browse _tsd_fp _tsd_allowed _tsd_keychg _tsd_sigstatus; do
            [ -n "$_tsd_sid" ] || continue
            _tsd_cache=$SOURCES_CACHE/$_tsd_sid.json
            _tsd_csha=$(tx_sha_opt "$_tsd_cache")
            _tsd_key=$(source_key_file "$_tsd_sid" 2>/dev/null || :)
            _tsd_ksha='none' _tsd_kfp=''
            if [ -n "$_tsd_key" ] && [ -r "$_tsd_key" ]; then
                _tsd_ksha=$(tx_sha_opt "$_tsd_key")
                _tsd_kfp=$(key_fingerprint "$_tsd_key" 2>/dev/null || :)
            fi
            printf 'source %s %s %s %s %s %s %s %s %s allowed=%s keychg=%s sig=%s cache=%s pin=%s pinfp=%s\n' \
                "$_tsd_sid" "$_tsd_url" "$_tsd_off" "$_tsd_en" "$_tsd_ver" "$_tsd_stale" "$_tsd_status" "$_tsd_browse" "$_tsd_fp" "$_tsd_allowed" "$_tsd_keychg" "$_tsd_sigstatus" "$_tsd_csha" "$_tsd_ksha" "$_tsd_kfp" >> "$_tsd_list"
        done < "$RUN/tx-digest.$$.src"
    fi
    for _tsd_p in "$ROOT"/packages/*; do
        [ -d "$_tsd_p" ] && [ ! -L "$_tsd_p" ] || continue
        _tsd_id=${_tsd_p##*/}
        valid_id "$_tsd_id" || continue
        _tsd_mf='none' _tsd_meta='none'
        [ -f "$_tsd_p/manifest.json" ] && _tsd_mf=$(tx_sha_opt "$_tsd_p/manifest.json")
        [ -f "$_tsd_p/metadata.json" ] && _tsd_meta=$(tx_sha_opt "$_tsd_p/metadata.json")
        _tsd_flags=''
        for _tsd_m in DISABLED INSTALLING QUARANTINED REBOOT_PENDING; do
            [ -e "$_tsd_p/$_tsd_m" ] && _tsd_flags="${_tsd_flags:+$_tsd_flags,}$_tsd_m"
        done
        _tsd_cfg='none'
        [ -f "$ROOT/config/$_tsd_id.json" ] && _tsd_cfg=$(tx_sha_opt "$ROOT/config/$_tsd_id.json")
        _tsd_entry='none'
        _tsd_ep=$("$JQ" -r 'if (.entrypoint | type) == "string" then .entrypoint else empty end' "$_tsd_p/manifest.json" 2>/dev/null || :)
        if [ -n "$_tsd_ep" ] && [ -f "$_tsd_p/$_tsd_ep" ] && [ ! -L "$_tsd_p/$_tsd_ep" ]; then
            _tsd_entry=$(tx_sha_opt "$_tsd_p/$_tsd_ep")
        fi
        printf 'package %s manifest=%s metadata=%s cfg=%s flags=%s entry=%s\n' \
            "$_tsd_id" "$_tsd_mf" "$_tsd_meta" "$_tsd_cfg" "$_tsd_flags" "$_tsd_entry" >> "$_tsd_list"
    done
    if [ -d "$ROOT/state" ]; then
        find "$ROOT/state" -type f -print 2>/dev/null | LC_ALL=C sort > "$RUN/tx-digest.$$.state"
        while IFS= read -r _tsd_sf; do
            [ -n "$_tsd_sf" ] || continue
            [ "$_tsd_sf" != "$TX_MARKER" ] || continue
            printf 'state %s %s\n' "${_tsd_sf#$ROOT/state/}" "$(tx_sha_opt "$_tsd_sf")" >> "$_tsd_list"
        done < "$RUN/tx-digest.$$.state"
    fi
    LC_ALL=C sort "$_tsd_list" -o "$_tsd_list"
    _tsd_out=$(sha256_file "$_tsd_list") || {
        rm -f "$_tsd_list" "$_tsd_rows" "$RUN/tx-digest.$$.src" "$RUN/tx-digest.$$.state"
        return 1
    }
    rm -f "$_tsd_list" "$_tsd_rows" "$RUN/tx-digest.$$.src" "$RUN/tx-digest.$$.state"
    printf '%s' "$_tsd_out"
}

tx_issue_plan_token() {
    _tip_op=$1 _tip_pkg=$2 _tip_sid=$3 _tip_data=$4 _tip_digest=$5
    tx_ensure_token_dir || return 1
    _tip_token=$(tx_random_token) || return 1
    _tip_now=$(tx_epoch)
    case $_tip_now in ''|*[!0-9]*) _tip_now=0;; esac
    _tip_expires=$((_tip_now + TX_TOKEN_TTL))
    _tip_file=$PLAN_TOKEN_DIR/$_tip_token.json
    _tip_tmp=$PLAN_TOKEN_DIR/.tmp.$$.$_tip_token
    if ! printf '%s' "$_tip_data" | "$JQ" -c \
        --arg token "$_tip_token" --argjson created "$_tip_now" --argjson expires "$_tip_expires" \
        --argjson ttl "$TX_TOKEN_TTL" --arg operation "$_tip_op" \
        --arg pkg "$_tip_pkg" --arg source_id "$_tip_sid" --arg boot_id "$(current_boot_id)" \
        --arg state_digest "$_tip_digest" '
        {token:$token, kind:"plan", created:$created, expires:$expires, ttl:$ttl,
         operation:$operation,
         pkg:(if $pkg == "" then null else $pkg end),
         source_id:(if $source_id == "" then null else $source_id end),
         boot_id:$boot_id, state_digest:$state_digest,
         steps:(.steps // []), requires_reboot:(.requires_reboot // false),
         warnings:(.warnings // [])}' > "$_tip_tmp" 2>/dev/null; then
        rm -f "$_tip_tmp"; return 1
    fi
    chmod 600 "$_tip_tmp" 2>/dev/null || :
    mv -f "$_tip_tmp" "$_tip_file" || { rm -f "$_tip_tmp"; return 1; }
    # Opportunistically remove expired plan tokens.
    for _tip_old in "$PLAN_TOKEN_DIR"/*.json; do
        [ -f "$_tip_old" ] || continue
        [ "$_tip_old" != "$_tip_file" ] || continue
        _tip_oe=$("$JQ" -r '.expires // 0' "$_tip_old" 2>/dev/null || printf '0')
        case $_tip_oe in ''|*[!0-9]*) _tip_oe=0;; esac
        [ "$_tip_now" -lt "$_tip_oe" ] 2>/dev/null || rm -f "$_tip_old"
    done
    printf '%s' "$_tip_token"
}

# Build resolver input JSON from installed packages and enabled source caches.
tx_build_resolver_input() {
    _tbi_op=$1 _tbi_pkg=$2 _tbi_sid=$3 _tbi_dest=$4
    _tbi_dir=$RUN/tx-input.$$
    rm -rf "$_tbi_dir"
    mkdir -p "$_tbi_dir" || return 1
    : > "$_tbi_dir/inst.jsonl"
    for _tbi_p in "$ROOT"/packages/*; do
        [ -d "$_tbi_p" ] && [ ! -L "$_tbi_p" ] || continue
        _tbi_id=${_tbi_p##*/}
        valid_id "$_tbi_id" || continue
        _tbi_mf=$(manifest_file "$_tbi_p" 2>/dev/null) || continue
        _tbi_q=false; [ ! -e "$_tbi_p/QUARANTINED" ] || _tbi_q=true
        _tbi_inst=false; [ ! -e "$_tbi_p/INSTALLING" ] || _tbi_inst=true
        _tbi_enabled=true
        [ "$_tbi_q" = false ] && [ ! -e "$_tbi_p/DISABLED" ] && [ ! -e "$_tbi_p/INSTALLING" ] || _tbi_enabled=false
        _tbi_reboot=false; [ ! -e "$_tbi_p/REBOOT_PENDING" ] || _tbi_reboot=true
        _tbi_cfg=$ROOT/config/$_tbi_id.json
        _tbi_sv='{}'
        if [ -r "$_tbi_cfg" ] && "$JQ" -e 'type == "object"' "$_tbi_cfg" >/dev/null 2>&1; then
            _tbi_sv=$(cat "$_tbi_cfg")
        fi
        _tbi_origin=$(installed_source "$_tbi_p" 2>/dev/null) || _tbi_origin='{"source_id":"official","source_name":"Nactopus Demo Source","official":true,"verified":false}'
        printf '%s' "$_tbi_origin" | "$JQ" -e 'type == "object"' >/dev/null 2>&1 || _tbi_origin='{"source_id":"official","source_name":"Nactopus Demo Source","official":true,"verified":false}'
        "$JQ" -c --argjson origin "$_tbi_origin" --argjson enabled "$_tbi_enabled" \
            --argjson q "$_tbi_q" --argjson installing "$_tbi_inst" --argjson sv "$_tbi_sv" '
            ($origin + {enabled:$enabled, quarantined:$q, installing:$installing, settings_values:$sv}) + .
            | .source_id = $origin.source_id
        ' "$_tbi_mf" >> "$_tbi_dir/inst.jsonl" 2>/dev/null || { rm -rf "$_tbi_dir"; return 1; }
    done
    "$JQ" -s 'if length == 0 then [] else . end' "$_tbi_dir/inst.jsonl" > "$_tbi_dir/inst.json" 2>/dev/null || {
        rm -rf "$_tbi_dir"; return 1; }
    ensure_sources_file >/dev/null 2>&1 || :
    source_rows > "$_tbi_dir/rows.json" 2>/dev/null || printf '[]\n' > "$_tbi_dir/rows.json"
    "$JQ" -e 'type == "array"' "$_tbi_dir/rows.json" >/dev/null 2>&1 || printf '[]\n' > "$_tbi_dir/rows.json"
    "$JQ" -r 'sort_by(.id)[] | [ (.id // ""), (if .enabled == true then "1" else "0" end), (if .verified == true then "1" else "0" end), (if .stale == true then "1" else "0" end), (if .install_allowed == true then "1" else "0" end), (if .key_changed == true then "1" else "0" end) ] | @tsv' "$_tbi_dir/rows.json" > "$_tbi_dir/rows.tsv" 2>/dev/null || : > "$_tbi_dir/rows.tsv"
    : > "$_tbi_dir/cat.jsonl"
    while IFS='	' read -r _tbi_s _tbi_en _tbi_ver _tbi_stale _tbi_allow _tbi_keychg; do
        [ -n "$_tbi_s" ] && [ "$_tbi_en" = 1 ] || continue
        _tbi_cache=$SOURCES_CACHE/$_tbi_s.json
        [ -f "$_tbi_cache" ] && [ ! -L "$_tbi_cache" ] || continue
        index_ok "$_tbi_cache" >/dev/null 2>&1 || continue
        _tbi_verjson=false; [ "$_tbi_ver" = 1 ] && _tbi_verjson=true
        _tbi_stalejson=false; [ "$_tbi_stale" = 1 ] && _tbi_stalejson=true
        _tbi_allowjson=false; [ "$_tbi_allow" = 1 ] && _tbi_allowjson=true
        _tbi_keychgjson=false; [ "$_tbi_keychg" = 1 ] && _tbi_keychgjson=true
        "$JQ" -c --arg sid "$_tbi_s" --argjson ver "$_tbi_verjson" --argjson stale "$_tbi_stalejson" \
            --argjson allowed "$_tbi_allowjson" --argjson keychg "$_tbi_keychgjson" '
            .packages[] |
            del(.install_allowed, .source_install_allowed, .source_verified, .source_enabled, .source_stale, .source_key_changed) |
            . + {source_id:$sid, source_enabled:true, source_verified:$ver, source_stale:$stale,
                 source_install_allowed:$allowed, source_key_changed:$keychg}
        ' "$_tbi_cache" >> "$_tbi_dir/cat.jsonl" 2>/dev/null || { rm -rf "$_tbi_dir"; return 1; }
    done < "$_tbi_dir/rows.tsv"
    "$JQ" -s 'if length == 0 then [] else . end' "$_tbi_dir/cat.jsonl" > "$_tbi_dir/cat.json" 2>/dev/null || {
        rm -rf "$_tbi_dir"; return 1; }
    _tbi_pkgjson=null; [ -n "$_tbi_pkg" ] && _tbi_pkgjson=$("$JQ" -cn --arg v "$_tbi_pkg" '$v')
    _tbi_sidjson=null; [ -n "$_tbi_sid" ] && _tbi_sidjson=$("$JQ" -cn --arg v "$_tbi_sid" '$v')
    if ! "$JQ" -n --arg operation "$_tbi_op" --argjson pkg "$_tbi_pkgjson" \
        --argjson source_id "$_tbi_sidjson" --arg manager "$NACTOPUS_VERSION" \
        --arg firmware "$(firmware)" --argjson hardware "$(hardware_json)" \
        --slurpfile installed "$_tbi_dir/inst.json" --slurpfile catalog "$_tbi_dir/cat.json" '
        {operation:$operation, pkg:$pkg, source_id:$source_id,
         manager_version:$manager, firmware:$firmware, hardware:$hardware,
         installed:$installed[0], catalog:$catalog[0]}' > "$_tbi_dest" 2>/dev/null; then
        rm -rf "$_tbi_dir"; return 1
    fi
    if [ -n "${NACTOPUS_KEEP_TX_INPUT:-}" ]; then
        cp "$_tbi_dir/inst.json" "$NACTOPUS_KEEP_TX_INPUT.inst.json" 2>/dev/null || :
        cp "$_tbi_dir/rows.json" "$NACTOPUS_KEEP_TX_INPUT.rows.json" 2>/dev/null || :
    fi
    rm -rf "$_tbi_dir"
    return 0
}

tx_run_resolver() {
    _trr_in=$1 _trr_out=$2
    [ -n "${RESOLVE_JQ:-}" ] && [ -r "$RESOLVE_JQ" ] || return 2
    "$JQ" -c -f "$RESOLVE_JQ" "$_trr_in" > "$_trr_out" 2>"$_trr_out.err" || return 1
    "$JQ" -e 'type == "object" and (.ok | type) == "boolean"' "$_trr_out" >/dev/null 2>&1 || return 1
    return 0
}

tx_fail_pre_mutation() { # code message data_json [workdir]
    _tfpm_code=$1 _tfpm_msg=$2 _tfpm_data=${3:-'{}'} _tfpm_work=${4:-}
    [ -z "$_tfpm_work" ] || rm -rf "$_tfpm_work"
    tx_lock_release
    tx_emit_result false "$_tfpm_code" "$_tfpm_msg" "$_tfpm_data"
    printf '%s\n' "$_tfpm_msg" >&2
    return 1
}

tx_bytes_to_kb() {
    _tbk_b=$1
    case $_tbk_b in ''|*[!0-9]*) printf '0'; return 0 ;; esac
    [ "$_tbk_b" -gt 0 ] 2>/dev/null || { printf '0'; return 0; }
    printf '%s' "$(( (_tbk_b + 1023) / 1024 ))"
}

tx_manifest_extra_kb() { # json_file
    _tme_file=$1
    [ -r "$_tme_file" ] && [ ! -L "$_tme_file" ] || { printf '0'; return 0; }
    _tme_bytes=$("$JQ" -r '
        def posint: if type == "number" and . > 0 then floor else 0 end;
        ((.archive_bytes // 0) | posint) +
        ((.download_bytes // 0) | posint) +
        (((.resources // {}) | if type == "object" then .temporary_bytes // 0 else 0 end) | posint)
    ' "$_tme_file" 2>/dev/null || printf '0')
    tx_bytes_to_kb "$_tme_bytes"
}

tx_catalog_extra_kb() { # catalog_file pkg_id source_id
    _tce_file=$1 _tce_pkg=$2 _tce_sid=$3
    [ -r "$_tce_file" ] && [ ! -L "$_tce_file" ] || { printf '0'; return 0; }
    _tce_bytes=$("$JQ" -r --arg id "$_tce_pkg" --arg sid "$_tce_sid" '
        def posint: if type == "number" and . > 0 then floor else 0 end;
        (first((.catalog // .packages // [])[]? | select(.id == $id and (($sid == "") or (.source_id // $sid) == $sid))) // {}) |
        ((.archive_bytes // 0) | posint) +
        ((.download_bytes // 0) | posint) +
        (((.resources // {}) | if type == "object" then .temporary_bytes // 0 else 0 end) | posint)
    ' "$_tce_file" 2>/dev/null || printf '0')
    tx_bytes_to_kb "$_tce_bytes"
}

tx_du_kb() {
    [ -e "$1" ] || { printf '0'; return 0; }
    _tdk=$(du -sk "$1" 2>/dev/null | awk '{print $1}') || _tdk=''
    case $_tdk in ''|*[!0-9]*) _tdk=0;; esac
    printf '%s' "$_tdk"
}

tx_df_avail_kb() {
    _tda_out=$(df -Pk "$1" 2>/dev/null) || _tda_out=$(df -k "$1" 2>/dev/null) || return 1
    _tda=$(printf '%s\n' "$_tda_out" | awk 'NR==2 {print $4; exit}')
    case $_tda in ''|*[!0-9]*) return 1;; esac
    printf '%s' "$_tda"
}

tx_check_space() { # label path needed_kb
    _tcs_label=$1 _tcs_path=$2 _tcs_need=$3
    _tcs_avail=$(tx_df_avail_kb "$_tcs_path") || {
        printf '{"label":"%s","required_kb":%s,"available_kb":null,"remedy":"Run df -Pk on %s"}' "$_tcs_label" "$_tcs_need" "$_tcs_path"
        return 1
    }
    if [ "$_tcs_avail" -lt "$_tcs_need" ] 2>/dev/null; then
        printf '{"label":"%s","required_kb":%s,"available_kb":%s,"remedy":"Free space before retrying."}' "$_tcs_label" "$_tcs_need" "$_tcs_avail"
        return 1
    fi
    return 0
}

tx_prepare_stage() { # action pkg source_id workroot -> stage content + config
    _tps_action=$1 _tps_pkg=$2 _tps_sid=$3 _tps_work=$4
    _tps_cache=$SOURCES_CACHE/$_tps_sid.json
    [ -f "$_tps_cache" ] && [ ! -L "$_tps_cache" ] || return 1
    _tps_swork=$_tps_work/stagework/$_tps_pkg
    rm -rf "$_tps_swork"
    mkdir -p "$_tps_swork" "$_tps_work/stage" "$_tps_work/defaults" "$_tps_work/config" || return 1
    if ! ( sid=$_tps_sid; stage_and_verify "$_tps_pkg" "$_tps_cache" "$_tps_swork" ) 2>"$_tps_work/stage-$_tps_pkg.err"; then
        return 1
    fi
    [ -d "$_tps_swork/content" ] && [ -f "$_tps_swork/defaults.json" ] || return 1
    rm -rf "$_tps_work/stage/$_tps_pkg"
    mv "$_tps_swork/content" "$_tps_work/stage/$_tps_pkg" || return 1
    mv "$_tps_swork/defaults.json" "$_tps_work/defaults/$_tps_pkg.json" || return 1
    if [ "$_tps_action" = update ] && [ -r "$ROOT/config/$_tps_pkg.json" ]; then
        _tps_old=$(cat "$ROOT/config/$_tps_pkg.json" 2>/dev/null) || return 1
        printf '%s' "$_tps_old" | "$JQ" -e 'type == "object"' >/dev/null 2>&1 || _tps_old='{}'
        validate_and_merge_config "$_tps_work/stage/$_tps_pkg/manifest.json" "$_tps_work/defaults/$_tps_pkg.json" "$_tps_old" true > "$_tps_work/config/$_tps_pkg.json" 2>/dev/null || return 1
    else
        cp "$_tps_work/defaults/$_tps_pkg.json" "$_tps_work/config/$_tps_pkg.json" || return 1
    fi
    "$JQ" -e 'type == "object"' "$_tps_work/config/$_tps_pkg.json" >/dev/null 2>&1 || return 1
    return 0
}

tx_compute_affected() { # steps.json inst.json outfile
    "$JQ" -nr --slurpfile steps "$1" --slurpfile inst "$2" '
        ($inst[0] | map({(.id): .}) | add // {}) as $imap |
        ($steps[0] | map(.pkg) | unique) as $seed |
        def closure($set):
            ([ $imap | to_entries[] |
               select((.value.depends // []) | any(.id as $d | ($set | index($d)) != null)) |
               .key ]) as $new |
            ($set + $new | unique) as $next |
            if ($next | length) == ($set | length) then $set else closure($next) end;
        closure($seed) | sort[]' > "$3"
}

tx_compute_suspend() { # steps.json inst.json resolution.json outfile
    "$JQ" -nr --slurpfile steps "$1" --slurpfile inst "$2" --slurpfile res "$3" '
        ($inst[0] | map({(.id): .}) | add // {}) as $imap |
        ($steps[0] | map(select(.action == "update") | .pkg) | unique) as $targets |
        def closure($set):
            ([ $imap | to_entries[] |
               select((.value.depends // []) | any(.id as $d | ($set | index($d)) != null)) |
               .key ]) as $new |
            ($set + $new | unique) as $next |
            if ($next | length) == ($set | length) then $set else closure($next) end;
        closure($targets) as $sus |
        ([ ($res[0].data.resolution.order // [])[] | select(($sus | index(.)) != null) ] | reverse) as $ordered |
        ([ $sus[] | select(($ordered | index(.)) == null) ] | sort) as $extra |
        ($ordered + $extra)[] as $id |
        select(($imap[$id].enabled == true) and ($imap[$id].quarantined != true) and ($imap[$id].installing != true)) |
        $id' > "$4"
}

tx_apply_execute() { # token_record_file input_file resolver_result_file result_out mode operation pkg source_id
    _tae_rec=$1 _tae_input=$2 _tae_result=$3 _tae_out=$4 _tae_mode=$5
    _tae_op=$6 _tae_pkg=$7 _tae_sid=$8
    _tae_work=$STAGE_ROOT/tx-apply-$$
    rm -rf "$_tae_work"
    mkdir -p "$_tae_work" || tx_fail_pre_mutation internal_error 'Cannot create transaction workspace.' '{}' '' > "$_tae_out" || :
    # Extract plan pieces.
    "$JQ" -c '.data.steps' "$_tae_result" > "$_tae_work/steps.json" || {
        tx_fail_pre_mutation internal_error 'Invalid plan result.' '{}' "$_tae_work" > "$_tae_out" || :; return 1; }
    "$JQ" -c '.data' "$_tae_result" > "$_tae_work/public.json" || return 1
    "$JQ" -c '.data.resolution' "$_tae_result" > "$_tae_work/resolution.json" || return 1
    "$JQ" -c '.installed' "$_tae_input" > "$_tae_work/inst.json" || return 1
    # Affected graph includes step packages and reverse dependents.
    tx_compute_affected "$_tae_work/steps.json" "$_tae_work/inst.json" "$_tae_work/affected.txt" || return 1
    _tae_affected_json=$("$JQ" -Rsc 'split("\n") | map(select(length > 0))' "$_tae_work/affected.txt")
    # Extract step rows early so preflight accounts for incoming archive/download/temp bytes.
    "$JQ" -r '.[] | [.action, .pkg, (.source_id // ""), (.from_version // ""), (.to_version // ""), (.reason // "")] | @tsv' "$_tae_work/steps.json" > "$_tae_work/steps.tsv" || return 1
    _tae_step_total=$(wc -l < "$_tae_work/steps.tsv" 2>/dev/null | tr -d ' ')
    case $_tae_step_total in ''|*[!0-9]*) _tae_step_total=0 ;; esac
    _tae_pre_need=0
    _tae_incoming_kb=0
    for _tae_id in $(cat "$_tae_work/affected.txt" 2>/dev/null); do
        [ -n "$_tae_id" ] || continue
        _tae_pre_need=$((_tae_pre_need + $(tx_du_kb "$ROOT/packages/$_tae_id") + $(tx_du_kb "$ROOT/config/$_tae_id.json") + 64))
    done
    while IFS='	' read -r _tae_act _tae_id _tae_s _tae_from _tae_to _tae_reason; do
        case $_tae_act in
            install|update)
                _tae_ekb=$(tx_catalog_extra_kb "$_tae_input" "$_tae_id" "$_tae_s")
                _tae_incoming_kb=$((_tae_incoming_kb + _tae_ekb))
                ;;
        esac
    done < "$_tae_work/steps.tsv"
    _tae_pre_need=$((_tae_pre_need + _tae_incoming_kb + $(tx_du_kb "$ROOT/state") + 256))
    if ! _tae_space=$(tx_check_space run "$RUN" "$_tae_pre_need"); then
        tx_fail_pre_mutation insufficient_space "Insufficient space for staging and rollback snapshots." "$_tae_space" "$_tae_work" > "$_tae_out" || :
        return 1
    fi
    if ! _tae_space=$(tx_check_space root "$ROOT" 256); then
        tx_fail_pre_mutation insufficient_space "Insufficient space on the installation filesystem." "$_tae_space" "$_tae_work" > "$_tae_out" || :
        return 1
    fi
    # Stage every install/update archive before any hook or marker mutation.
    _tae_has_stage=false
    _tae_step_idx=0
    while IFS='	' read -r _tae_act _tae_id _tae_s _tae_from _tae_to _tae_reason; do
        [ -n "$_tae_act" ] || continue
        _tae_step_idx=$((_tae_step_idx + 1))
        case $_tae_act in
            install|update)
                _tae_has_stage=true
                NACTOPUS_STEP_INDEX=$_tae_step_idx NACTOPUS_STEP_TOTAL=$_tae_step_total \
                    write_progress staging 20 "Staging $_tae_id ($_tae_step_idx/$_tae_step_total)..." "$_tae_step_idx" "$_tae_step_total"
                # Verify source verification/state under the mutation lock.
                ensure_sources_file >/dev/null 2>&1 || :
                _tae_rows=$RUN/tx-apply-sources.$$
                source_rows > "$_tae_rows" 2>/dev/null || printf '[]\n' > "$_tae_rows"
                if ! "$JQ" -e --arg sid "$_tae_s" 'any(.[]; .id == $sid and .enabled == true and .stale != true and .key_changed != true and (.signature_status // "") != "invalid" and .install_allowed == true)' "$_tae_rows" >/dev/null 2>&1; then
                    rm -f "$_tae_rows"
                    _tae_data=$("$JQ" -cn --arg id "$_tae_id" --arg sid "$_tae_s" '{blocking_id:$id,required:$sid,available:[],remedy:"Verify or explicitly approve the source and sync it before applying."}')
                    tx_fail_pre_mutation source_unverified "Source $_tae_s is not approved/verified or is stale for $_tae_id." "$_tae_data" "$_tae_work" > "$_tae_out" || :
                    return 1
                fi
                rm -f "$_tae_rows"
                if ! NACTOPUS_STEP_INDEX=$_tae_step_idx NACTOPUS_STEP_TOTAL=$_tae_step_total \
                    tx_prepare_stage "$_tae_act" "$_tae_id" "$_tae_s" "$_tae_work"; then
                    _tae_detail=$(cat "$_tae_work/stage-$_tae_id.err" 2>/dev/null | tr '\r\n' '  ' | sed 's/[[:space:]]*$//')
                    [ -n "$_tae_detail" ] || _tae_detail="Cannot stage $_tae_id."
                    _tae_data=$("$JQ" -cn --arg id "$_tae_id" --arg detail "$_tae_detail" '{blocking_id:$id,required:"verified archive",available:[],remedy:"Fix the package archive/source and replan.",detail:$detail}')
                    tx_fail_pre_mutation stage_failed "$_tae_detail" "$_tae_data" "$_tae_work" > "$_tae_out" || :
                    return 1
                fi ;;
        esac
    done < "$_tae_work/steps.tsv"
    # Preflight RAM staging/rollback and persistent space.
    _tae_need_run=0 _tae_need_root=0
    for _tae_id in $(cat "$_tae_work/affected.txt" 2>/dev/null); do
        [ -n "$_tae_id" ] || continue
        _tae_need_run=$((_tae_need_run + $(tx_du_kb "$ROOT/packages/$_tae_id") + $(tx_du_kb "$ROOT/config/$_tae_id.json") + 64))
    done
    _tae_need_run=$((_tae_need_run + $(tx_du_kb "$ROOT/state") + 64))
    if [ "$_tae_has_stage" = true ]; then
        for _tae_p in "$_tae_work/stage"/*; do
            [ -d "$_tae_p" ] || continue
            _tae_need_root=$((_tae_need_root + $(tx_du_kb "$_tae_p") + 64))
            _tae_need_run=$((_tae_need_run + $(tx_manifest_extra_kb "$_tae_p/manifest.json")))
        done
        _tae_need_root=$((_tae_need_root + $(tx_du_kb "$_tae_work/config") + 64))
    fi
    if ! _tae_space=$(tx_check_space run "$RUN" "$_tae_need_run"); then
        tx_fail_pre_mutation insufficient_space "Insufficient space for transaction rollback snapshots." "$_tae_space" "$_tae_work" > "$_tae_out" || :
        return 1
    fi
    if ! _tae_space=$(tx_check_space root "$ROOT" "$_tae_need_root"); then
        tx_fail_pre_mutation insufficient_space "Insufficient space for staged packages and configs." "$_tae_space" "$_tae_work" > "$_tae_out" || :
        return 1
    fi
    # Snapshot files, state, config and reboot flags in RAM.
    mkdir -p "$_tae_work/snap/packages" "$_tae_work/snap/config" "$_tae_work/snap/state" || {
        tx_fail_pre_mutation internal_error 'Cannot create snapshot directory.' '{}' "$_tae_work" > "$_tae_out" || :; return 1; }
    : > "$_tae_work/snap/ids.txt"
    : > "$_tae_work/snap/old-active.txt"
    while IFS= read -r _tae_id; do
        [ -n "$_tae_id" ] || continue
        printf '%s\n' "$_tae_id" >> "$_tae_work/snap/ids.txt"
        if [ -d "$ROOT/packages/$_tae_id" ] && [ ! -L "$ROOT/packages/$_tae_id" ]; then
            cp -Rp "$ROOT/packages/$_tae_id" "$_tae_work/snap/packages/$_tae_id" || {
                tx_fail_pre_mutation internal_error "Cannot snapshot package $_tae_id." '{}' "$_tae_work" > "$_tae_out" || :; return 1; }
        fi
        if [ -f "$ROOT/config/$_tae_id.json" ] && [ ! -L "$ROOT/config/$_tae_id.json" ]; then
            cp -p "$ROOT/config/$_tae_id.json" "$_tae_work/snap/config/$_tae_id.json" || {
                tx_fail_pre_mutation internal_error "Cannot snapshot config $_tae_id." '{}' "$_tae_work" > "$_tae_out" || :; return 1; }
        fi
        _tae_old_en=$("$JQ" -r --arg id "$_tae_id" '(first(.[] | select(.id == $id)) // {}) | if .enabled == true then "1" else "0" end' "$_tae_work/inst.json" 2>/dev/null || printf '0')
        [ "$_tae_old_en" = 1 ] && printf '%s\n' "$_tae_id" >> "$_tae_work/snap/old-active.txt"
    done < "$_tae_work/affected.txt"
    if [ -d "$ROOT/state" ]; then
        cp -Rp "$ROOT/state/." "$_tae_work/snap/state/" 2>/dev/null || {
            tx_fail_pre_mutation internal_error 'Cannot snapshot state directory.' '{}' "$_tae_work" > "$_tae_out" || :; return 1; }
    fi
    rm -f "$_tae_work/snap/state/transaction-in-progress" 2>/dev/null || :
    # Minimal persistent in-progress marker before any mutation.
    _tae_now=$(tx_utc_now)
    "$JQ" -n --arg operation "$_tae_op" --arg pkg "$_tae_pkg" --arg source_id "$_tae_sid" \
        --arg started_at "$_tae_now" --argjson started_epoch "$(tx_epoch)" \
        --arg boot_id "$(current_boot_id)" --argjson affected "$_tae_affected_json" '
        {schema_version:1, operation:$operation,
         pkg:(if $pkg == "" then null else $pkg end),
         source_id:(if $source_id == "" then null else $source_id end),
         started_at:$started_at, started_epoch:$started_epoch, boot_id:$boot_id,
         affected:$affected}' > "$TX_MARKER.tmp.$$" 2>/dev/null &&
        chmod 600 "$TX_MARKER.tmp.$$" 2>/dev/null &&
        mv -f "$TX_MARKER.tmp.$$" "$TX_MARKER" || {
            rm -f "$TX_MARKER.tmp.$$"
            tx_fail_pre_mutation internal_error 'Cannot write transaction marker.' '{}' "$_tae_work" > "$_tae_out" || :
            return 1
        }
    TX_MARKER_ACTIVE=1
    : > "$_tae_work/started.log"
    : > "$_tae_work/done.log"
    : > "$_tae_work/activated.log"
    : > "$_tae_work/activated-done.log"

    tx_rollback() { # failure_code failure_message
        _trb_code=$1 _trb_msg=$2
        _trb_failed=false
        # Disable any packages activated during this transaction (reverse order).
        if [ -s "$_tae_work/activated.log" ]; then
            awk '{a[NR]=$0} END{for(i=NR;i>=1;i--) print a[i]}' "$_tae_work/activated.log" |
            while IFS='	' read -r _trb_act _trb_id; do
                [ -n "$_trb_id" ] || continue
                if [ -d "$ROOT/packages/$_trb_id" ] && [ ! -L "$ROOT/packages/$_trb_id" ]; then
                    run_hook "$ROOT/packages/$_trb_id" "$_trb_id" disable.sh || exit 77
                fi
            done
            [ $? -ne 77 ] || _trb_failed=true
        fi
        # Unwind completed steps in reverse order.
        if [ -s "$_tae_work/done.log" ]; then
            awk '{a[NR]=$0} END{for(i=NR;i>=1;i--) print a[i]}' "$_tae_work/done.log" |
            while IFS='	' read -r _trb_act _trb_id; do
                [ -n "$_trb_id" ] || continue
                case $_trb_act in
                    install|update)
                        if [ -d "$ROOT/packages/$_trb_id" ] && [ ! -L "$ROOT/packages/$_trb_id" ]; then
                            if [ ! -e "$ROOT/packages/$_trb_id/DISABLED" ]; then
                                run_hook "$ROOT/packages/$_trb_id" "$_trb_id" disable.sh || exit 77
                            fi
                            if [ -f "$ROOT/packages/$_trb_id/uninstall.sh" ] && [ ! -L "$ROOT/packages/$_trb_id/uninstall.sh" ]; then
                                run_hook "$ROOT/packages/$_trb_id" "$_trb_id" uninstall.sh || exit 77
                            fi
                            rm -rf "$ROOT/packages/$_trb_id" || exit 77
                        fi ;;
                    uninstall)
                        # Restore directory first below, then run install.sh if present.
                        : ;;
                esac
            done
            [ $? -ne 77 ] || _trb_failed=true
        fi
        # Restore snapshots (packages, configs, state/markers/reboot flags).
        while IFS= read -r _trb_id; do
            [ -n "$_trb_id" ] || continue
            rm -rf "$ROOT/packages/$_trb_id" 2>/dev/null || _trb_failed=true
            if [ -d "$_tae_work/snap/packages/$_trb_id" ]; then
                mkdir -p "$ROOT/packages" || _trb_failed=true
                cp -Rp "$_tae_work/snap/packages/$_trb_id" "$ROOT/packages/$_trb_id" 2>/dev/null || _trb_failed=true
            fi
            rm -f "$ROOT/config/$_trb_id.json" 2>/dev/null || _trb_failed=true
            if [ -f "$_tae_work/snap/config/$_trb_id.json" ]; then
                mkdir -p "$ROOT/config" || _trb_failed=true
                cp -p "$_tae_work/snap/config/$_trb_id.json" "$ROOT/config/$_trb_id.json" 2>/dev/null || _trb_failed=true
            fi
        done < "$_tae_work/snap/ids.txt"
        # Restore root state (removes transaction marker and restores markers).
        rm -rf "$ROOT/state" 2>/dev/null || _trb_failed=true
        cp -Rp "$_tae_work/snap/state" "$ROOT/state" 2>/dev/null || mkdir -p "$ROOT/state" || _trb_failed=true
        # Re-run install hook for rolled-back uninstall steps that were completed.
        if [ -s "$_tae_work/done.log" ]; then
            while IFS='	' read -r _trb_act _trb_id; do
                [ "$_trb_act" = uninstall ] || continue
                [ -n "$_trb_id" ] || continue
                if [ -d "$ROOT/packages/$_trb_id" ] && [ -f "$ROOT/packages/$_trb_id/install.sh" ] && [ ! -L "$ROOT/packages/$_trb_id/install.sh" ]; then
                    if ! run_hook "$ROOT/packages/$_trb_id" "$_trb_id" install.sh; then _trb_failed=true; fi
                fi
            done < "$_tae_work/done.log"
        fi
        # Reapply old active packages and old settings (dependency order).
        if [ -s "$_tae_work/snap/old-active.txt" ]; then
            "$JQ" -nr --slurpfile res "$_tae_work/resolution.json" --rawfile active "$_tae_work/snap/old-active.txt" '
                (($active | split("\n")) | map(select(length > 0))) as $act |
                ([ ($res[0].order // [])[] | select(($act | index(.)) != null) ] +
                 ([ $act[] | . as $a | select((($res[0].order // []) | index($a)) == null) ] | sort))[]' \
                > "$_tae_work/old-active-order.txt" 2>/dev/null || cp "$_tae_work/snap/old-active.txt" "$_tae_work/old-active-order.txt"
            while IFS= read -r _trb_id; do
                [ -n "$_trb_id" ] || continue
                [ -d "$ROOT/packages/$_trb_id" ] && [ ! -L "$ROOT/packages/$_trb_id" ] || continue
                [ ! -e "$ROOT/state/tweaks-disabled" ] || continue
                if [ -f "$ROOT/packages/$_trb_id/enable.sh" ]; then
                    if ! run_hook "$ROOT/packages/$_trb_id" "$_trb_id" enable.sh; then _trb_failed=true; fi
                fi
                if [ -f "$ROOT/packages/$_trb_id/apply.sh" ]; then
                    if ! run_hook "$ROOT/packages/$_trb_id" "$_trb_id" apply.sh; then _trb_failed=true; fi
                fi
            done < "$_tae_work/old-active-order.txt"
        fi
        if [ "$_trb_failed" = false ]; then
            rm -f "$TX_MARKER" 2>/dev/null || :
            TX_MARKER_ACTIVE=0
            _trb_data=$("$JQ" -cn --arg cause "$_trb_msg" --argjson steps "$(cat "$_tae_work/steps.json" 2>/dev/null || printf '[]')" '{rolled_back:true,cause:$cause,steps:$steps,remedy:"Review the cause and recreate the plan."}')
            tx_emit_result false "$_trb_code" "$_trb_msg Previous state restored." "$_trb_data" > "$_tae_out"
            true
        else
            # Quarantine failed recovery and affected dependents.
            _trb_quar=$RUN/tx-quarantine.$$
            "$JQ" -nr --slurpfile inst "$_tae_work/inst.json" --rawfile affected "$_tae_work/affected.txt" '
                ($inst[0] | map({(.id): .}) | add // {}) as $imap |
                (($affected | split("\n")) | map(select(length > 0))) as $seed |
                def closure($set):
                    ([ $imap | to_entries[] |
                       select((.value.depends // []) | any(.id as $d | ($set | index($d)) != null)) |
                       .key ]) as $new |
                    ($set + $new | unique) as $next |
                    if ($next | length) == ($set | length) then $set else closure($next) end;
                closure($seed) | sort[]' > "$_trb_quar" 2>/dev/null || cp "$_tae_work/snap/ids.txt" "$_trb_quar"
            _trb_qjson='[]'
            _trb_qlist=''
            while IFS= read -r _trb_id; do
                [ -n "$_trb_id" ] || continue
                valid_id "$_trb_id" || continue
                [ -d "$ROOT/packages/$_trb_id" ] || continue
                quarantine "$ROOT/packages/$_trb_id" "recovery-failed"
                _trb_qlist="$_trb_qlist $_trb_id"
            done < "$_trb_quar"
            [ -n "$_trb_qlist" ] && _trb_qjson=$("$JQ" -cn --arg s "$_trb_qlist" '$s | split(" ") | map(select(length>0))')
            : > "$ROOT/state/tweaks-disabled" 2>/dev/null || :
            _trb_rs=$("$JQ" -cn --arg msg "$_trb_msg" --argjson q "$_trb_qjson" '{cause:$msg,quarantined:$q,rescue_steps:["Boot enters safe mode until verified repair or removal.","Disable or uninstall quarantined packages: \(($q | join(", "))).","Run rescue reset only after verifying consistent state, then remove the transaction marker."]}')
            "$JQ" -cn --arg operation "$_tae_op" --arg pkg "$_tae_pkg" --arg source_id "$_tae_sid" \
                --arg failed_at "$(tx_utc_now)" --argjson failed_epoch "$(tx_epoch)" \
                --arg boot_id "$(current_boot_id)" --argjson affected "$_tae_affected_json" \
                --argjson quarantined "$_trb_qjson" --arg cause "$_trb_msg" '
                {schema_version:1, operation:$operation,
                 pkg:(if $pkg == "" then null else $pkg end),
                 source_id:(if $source_id == "" then null else $source_id end),
                 failed:true, rollback:"failed", failed_at:$failed_at, failed_epoch:$failed_epoch,
                 boot_id:$boot_id, affected:$affected, quarantined:$quarantined, cause:$cause}' \
                > "$TX_MARKER.tmp.$$" 2>/dev/null && chmod 600 "$TX_MARKER.tmp.$$" 2>/dev/null &&
                mv -f "$TX_MARKER.tmp.$$" "$TX_MARKER" 2>/dev/null || {
                    rm -f "$TX_MARKER.tmp.$$"
                    _trb_rs='{"cause":"rollback failed and marker could not be updated","quarantined":[],"rescue_steps":["Do not reboot; inspect /opt/nactopus/state manually."]}'
                }
            TX_MARKER_ACTIVE=1
            rm -f "$_trb_quar" 2>/dev/null || :
            tx_emit_result false rollback_failed "Transaction failed and rollback recovery failed: $_trb_msg" "$_trb_rs" > "$_tae_out"
            false
        fi
    }

    tx_fail_after_mutation() { # code message
        _tfm_code=$1 _tfm_msg=$2
        if tx_rollback "$_tfm_code" "$_tfm_msg"; then
            rm -rf "$_tae_work" 2>/dev/null || :
            tx_lock_release
            return 1
        else
            rm -rf "$_tae_work" 2>/dev/null || :
            tx_lock_release
            return 1
        fi
    }

    # Disable active dependents first, then update targets themselves.
    tx_compute_suspend "$_tae_work/steps.json" "$_tae_work/inst.json" "$_tae_work/resolution.json" "$_tae_work/suspend.txt" || {
        tx_fail_after_mutation internal_error 'Cannot compute dependent graph.' >/dev/null 2>&1 || :; return 1; }
    while IFS= read -r _tae_id; do
        [ -n "$_tae_id" ] || continue
        _tae_p=$ROOT/packages/$_tae_id
        [ -d "$_tae_p" ] && [ ! -L "$_tae_p" ] || continue
        if [ -e "$_tae_p/DISABLED" ] || [ -e "$_tae_p/QUARANTINED" ] || [ -e "$_tae_p/INSTALLING" ]; then continue; fi
        if ! run_hook "$_tae_p" "$_tae_id" disable.sh; then
            tx_fail_after_mutation hook_failed "disable.sh failed while suspending $_tae_id."
            return 1
        fi
        : > "$_tae_p/DISABLED" || { tx_fail_after_mutation internal_error "Cannot mark $_tae_id disabled."; return 1; }
    done < "$_tae_work/suspend.txt"

    # Execute mutation steps in plan order (prerequisites before dependents).
    _tae_step_idx=0
    while IFS='	' read -r _tae_act _tae_id _tae_s _tae_from _tae_to _tae_reason; do
        [ -n "$_tae_act" ] || continue
        _tae_step_idx=$((_tae_step_idx + 1))
        _tae_pct=50
        if [ "$_tae_step_total" -gt 0 ] 2>/dev/null; then
            _tae_pct=$((50 + (_tae_step_idx * 35 / _tae_step_total)))
        fi
        case $_tae_act in
            enable)
                # Activation is performed after all file mutations and installs.
                continue ;;
        esac
        write_progress "$_tae_act" "$_tae_pct" "Running $_tae_act for $_tae_id ($_tae_step_idx/$_tae_step_total)..." "$_tae_step_idx" "$_tae_step_total"
        printf '%s\t%s\n' "$_tae_act" "$_tae_id" >> "$_tae_work/started.log"
        _tae_p=$ROOT/packages/$_tae_id
        case $_tae_act in
            install|update)
                _tae_stage=$_tae_work/stage/$_tae_id
                _tae_cfg=$_tae_work/config/$_tae_id.json
                if [ "$_tae_act" = install ] && [ -e "$_tae_p" ]; then
                    tx_fail_after_mutation already_installed "Package $_tae_id is already installed."
                    return 1
                fi
                if [ "$_tae_act" = update ] && [ ! -d "$_tae_p" ]; then
                    tx_fail_after_mutation not_installed "Package $_tae_id is not installed."
                    return 1
                fi
                rm -rf "$_tae_p" || { tx_fail_after_mutation internal_error "Cannot replace $_tae_id."; return 1; }
                mv "$_tae_stage" "$_tae_p" || { tx_fail_after_mutation internal_error "Cannot install $_tae_id files."; return 1; }
                mkdir -p "$ROOT/config" || { tx_fail_after_mutation internal_error 'Cannot create config directory.'; return 1; }
                cp "$_tae_cfg" "$ROOT/config/$_tae_id.json.$$" && chmod 644 "$ROOT/config/$_tae_id.json.$$" &&
                    mv -f "$ROOT/config/$_tae_id.json.$$" "$ROOT/config/$_tae_id.json" || {
                    rm -f "$ROOT/config/$_tae_id.json.$$"
                    tx_fail_after_mutation internal_error "Cannot write config for $_tae_id."
                    return 1
                }
                if ! run_hook "$_tae_p" "$_tae_id" install.sh; then
                    tx_fail_after_mutation hook_failed "install.sh failed for $_tae_id."
                    return 1
                fi
                rm -f "$_tae_p/INSTALLING" || { tx_fail_after_mutation internal_error "Cannot finish install for $_tae_id."; return 1; }
                p=$_tae_p; mark_reboot || { tx_fail_after_mutation internal_error "Cannot record reboot for $_tae_id."; return 1; }
                ;;
            uninstall)
                if [ -e "$_tae_p/DISABLED" ]; then :; else
                    if ! run_hook "$_tae_p" "$_tae_id" disable.sh; then
                        tx_fail_after_mutation hook_failed "disable.sh failed for $_tae_id."
                        return 1
                    fi
                    : > "$_tae_p/DISABLED" || { tx_fail_after_mutation internal_error "Cannot mark $_tae_id disabled."; return 1; }
                fi
                if ! run_hook "$_tae_p" "$_tae_id" uninstall.sh; then
                    tx_fail_after_mutation hook_failed "uninstall.sh failed for $_tae_id."
                    return 1
                fi
                rm -rf "$_tae_p" || { tx_fail_after_mutation internal_error "Cannot remove $_tae_id."; return 1; }
                rm -f "$ROOT/config/$_tae_id.json" 2>/dev/null || :
                ;;
            disable)
                if ! run_hook "$_tae_p" "$_tae_id" disable.sh; then
                    tx_fail_after_mutation hook_failed "disable.sh failed for $_tae_id."
                    return 1
                fi
                : > "$_tae_p/DISABLED" || { tx_fail_after_mutation internal_error "Cannot mark $_tae_id disabled."; return 1; }
                rm -f "$_tae_p/QUARANTINED" 2>/dev/null || :
                p=$_tae_p; mark_reboot || { tx_fail_after_mutation internal_error "Cannot record reboot for $_tae_id."; return 1; }
                ;;
            *)
                tx_fail_after_mutation invalid_input "Unsupported step action: $_tae_act"
                return 1 ;;
        esac
        printf '%s\t%s\n' "$_tae_act" "$_tae_id" >> "$_tae_work/done.log"
    done < "$_tae_work/steps.tsv"

    # Activation phase: restore enabled state, enable prerequisites first, apply settings.
    _tae_desired=$_tae_work/resolution.json
    _tae_aff_json=$_tae_affected_json
    "$JQ" -nr --slurpfile res "$_tae_work/resolution.json" --argjson affected "$_tae_aff_json" '
        (($res[0].desired_enabled // {})) as $des |
        ([ ($res[0].order // [])[] | select(($affected | index(.)) != null and $des[.] == true) ])[]' \
        > "$_tae_work/activate-order.txt" 2>/dev/null || cp "$_tae_work/snap/old-active.txt" "$_tae_work/activate-order.txt"
    while IFS= read -r _tae_id; do
        [ -n "$_tae_id" ] || continue
        _tae_p=$ROOT/packages/$_tae_id
        [ -d "$_tae_p" ] && [ ! -L "$_tae_p" ] || {
            tx_fail_after_mutation internal_error "Package $_tae_id is missing during activation."
            return 1
        }
        if [ ! -e "$_tae_p/DISABLED" ] && [ ! -e "$_tae_p/QUARANTINED" ] && [ ! -e "$_tae_p/INSTALLING" ]; then
            continue
        fi
        if [ -e "$ROOT/state/tweaks-disabled" ]; then
            if [ "$_tae_op" = enable ]; then
                tx_fail_after_mutation tweaks_disabled "Tweaks are disabled by rescue."
                return 1
            fi
            continue
        fi
        printf 'activate\t%s\n' "$_tae_id" >> "$_tae_work/activated.log"
        write_progress activating 90 "Activating $_tae_id..." "$_tae_step_total" "$_tae_step_total"
        if ! run_hook "$_tae_p" "$_tae_id" enable.sh; then
            tx_fail_after_mutation hook_failed "enable.sh failed for $_tae_id."
            return 1
        fi
        if ! run_hook "$_tae_p" "$_tae_id" apply.sh; then
            tx_fail_after_mutation hook_failed "apply.sh failed for $_tae_id."
            return 1
        fi
        rm -f "$_tae_p/DISABLED" || { tx_fail_after_mutation internal_error "Cannot finish enable for $_tae_id."; return 1; }
        p=$_tae_p; mark_reboot || { tx_fail_after_mutation internal_error "Cannot record reboot for $_tae_id."; return 1; }
        printf 'activate\t%s\n' "$_tae_id" >> "$_tae_work/activated-done.log"
    done < "$_tae_work/activate-order.txt"

    # Commit only after every step and activation succeeded.
    rm -f "$TX_MARKER" 2>/dev/null || :
    if [ -e "$TX_MARKER" ]; then
        tx_fail_after_mutation internal_error 'Cannot clear transaction marker.'
        return 1
    fi
    TX_MARKER_ACTIVE=0
    _tae_public=$("$JQ" -cn --slurpfile res "$_tae_result" --slurpfile steps "$_tae_work/steps.json" '
        ($steps[0] | map(.pkg)) as $applied |
        {steps:$res[0].data.steps, requires_reboot:($res[0].data.requires_reboot // false),
         warnings:($res[0].data.warnings // []), applied:$applied,
         rolled_back:false}' 2>/dev/null) || _tae_public='{"applied":[],"steps":[],"requires_reboot":false,"warnings":[]}'
    tx_emit_result true ok '' "$_tae_public" > "$_tae_out"
    rm -rf "$_tae_work" 2>/dev/null || :
    tx_lock_release
    return 0
}

cmd_plan() {
    _cp_op=${1:-} _cp_pkg=${2:-} _cp_sid=${3:-}
    if [ $# -lt 1 ] || [ $# -gt 3 ]; then
        tx_emit_result false invalid_input 'Usage: plan OP [PKG [SOURCE]]' '{}'; printf '%s\n' 'Usage: plan OP [PKG [SOURCE]]' >&2; return 1
    fi
    case $_cp_op in install|update|update_all|enable|disable|uninstall) ;; *)
        tx_emit_result false invalid_input "Unknown operation: $_cp_op" '{}'; printf '%s\n' "Unknown operation: $_cp_op" >&2; return 1 ;;
    esac
    if [ "$_cp_op" = update_all ]; then
        if [ $# -ne 1 ]; then
            tx_emit_result false invalid_input 'update_all takes no package or source.' '{}'; printf '%s\n' 'update_all takes no package or source.' >&2; return 1
        fi
    else
        [ $# -ge 2 ] || { tx_emit_result false invalid_input 'Missing package id.' '{}'; printf '%s\n' 'Missing package id.' >&2; return 1; }
        valid_id "$_cp_pkg" || { tx_emit_result false invalid_input 'Invalid package ID.' '{}'; printf '%s\n' 'Invalid package ID.' >&2; return 1; }
        if [ -n "$_cp_sid" ]; then valid_id "$_cp_sid" || { tx_emit_result false invalid_input 'Invalid source ID.' '{}'; printf '%s\n' 'Invalid source ID.' >&2; return 1; }; fi
    fi
    if [ -e "$TX_MARKER" ]; then
        tx_emit_result false recovery_required 'A completed or interrupted transaction requires repair or removal first.' '{"remedy":"Boot enters safe mode until the transaction marker is cleared by verified repair or removal."}'
        printf '%s\n' 'A transaction requires repair or removal first.' >&2
        return 1
    fi
    tx_lock_acquire || { tx_emit_result false busy 'Another operation is in progress.' '{}'; printf '%s\n' 'Another operation is in progress.' >&2; return 1; }
    _cp_work=$RUN/tx-plan-$$
    mkdir -p "$_cp_work" || { tx_lock_release; tx_emit_result false internal_error 'Cannot create planning workspace.' '{}'; return 1; }
    if ! tx_build_resolver_input "$_cp_op" "$_cp_pkg" "$_cp_sid" "$_cp_work/input.json"; then
        tx_fail_pre_mutation internal_error 'Cannot collect installed and catalog state.' '{}' "$_cp_work"
        return 1
    fi
    if ! tx_run_resolver "$_cp_work/input.json" "$_cp_work/result.json"; then
        _cp_err=$(cat "$_cp_work/result.json.err" 2>/dev/null | tr '\r\n' '  ')
        tx_fail_pre_mutation internal_error "Resolver failed: ${_cp_err:-invalid resolver input or helper}" '{}' "$_cp_work"
        return 1
    fi
    if ! "$JQ" -e '.ok == true' "$_cp_work/result.json" >/dev/null 2>&1; then
        _cp_code=$("$JQ" -r '.code // "error"' "$_cp_work/result.json" 2>/dev/null || printf 'error')
        _cp_msg=$("$JQ" -r '.message // "Planning failed."' "$_cp_work/result.json" 2>/dev/null || printf 'Planning failed.')
        _cp_data=$("$JQ" -c 'if (.data | type) == "object" then .data else {} end' "$_cp_work/result.json" 2>/dev/null || printf '{}')
        tx_fail_pre_mutation "$_cp_code" "$_cp_msg" "$_cp_data" "$_cp_work"
        return 1
    fi
    _cp_digest=$(tx_state_digest) || { tx_fail_pre_mutation internal_error 'Cannot compute state digest.' '{}' "$_cp_work"; return 1; }
    _cp_public=$("$JQ" -c '{steps:(.data.steps // []), requires_reboot:(.data.requires_reboot // false), warnings:(.data.warnings // [])}' "$_cp_work/result.json")
    _cp_token=$(tx_issue_plan_token "$_cp_op" "$_cp_pkg" "$_cp_sid" "$_cp_public" "$_cp_digest")
    if [ -z "$_cp_token" ]; then
        tx_fail_pre_mutation internal_error 'Cannot create plan token.' '{}' "$_cp_work"
        return 1
    fi
    rm -rf "$_cp_work"
    tx_lock_release
    _cp_out_data=$(printf '%s' "$_cp_public" | "$JQ" -c --arg token "$_cp_token" '. + {plan_token:$token}')
    tx_emit_result true ok '' "$_cp_out_data"
    return 0
}

cmd_apply_plan() {
    if [ $# -ne 1 ]; then
        tx_emit_result false invalid_input 'Usage: apply-plan TOKEN' '{}'; printf '%s\n' 'Usage: apply-plan TOKEN' >&2; return 1
    fi
    _cap_token=$1
    case $_cap_token in ''|*[!A-Za-z0-9_-]*) tx_emit_result false invalid_input 'Invalid plan token.' '{}'; printf '%s\n' 'Invalid plan token.' >&2; return 1;; esac
    [ "${#_cap_token}" -ge 16 ] || { tx_emit_result false invalid_input 'Invalid plan token.' '{}'; printf '%s\n' 'Invalid plan token.' >&2; return 1; }
    tx_lock_acquire || { tx_emit_result false busy 'Another operation is in progress.' '{}'; printf '%s\n' 'Another operation is in progress.' >&2; return 1; }
    _cap_work=$RUN/tx-apply-plan-$$
    _cap_result=$RUN/tx-apply-result-$$.json
    rm -rf "$_cap_work"; mkdir -p "$_cap_work" || { tx_lock_release; tx_emit_result false internal_error 'Cannot create apply workspace.' '{}'; return 1; }
    if [ -e "$TX_MARKER" ]; then
        tx_fail_pre_mutation recovery_required 'A completed or interrupted transaction requires repair or removal first.' '{}' "$_cap_work" > "$_cap_result" 2>/dev/null || :
        cat "$_cap_result"; rm -f "$_cap_result" 2>/dev/null || :; tx_lock_release; return 1
    fi
    _cap_tokfile=$PLAN_TOKEN_DIR/$_cap_token.json
    if [ ! -f "$_cap_tokfile" ] || [ -L "$_cap_tokfile" ]; then
        _cap_err=$("$JQ" -cn '{ok:false,code:"invalid_token",message:"Plan token is invalid or already used.",data:{remedy:"Create a new plan."}}')
        tx_fail_pre_mutation invalid_token 'Plan token is invalid or already used.' '{"remedy":"Create a new plan."}' "$_cap_work" > "$_cap_result" 2>/dev/null || :
        cat "$_cap_result"; rm -f "$_cap_result" 2>/dev/null || :; tx_lock_release; return 1
    fi
    _cap_used=$PLAN_TOKEN_DIR/.used.$$.$_cap_token
    if ! mv -f "$_cap_tokfile" "$_cap_used" 2>/dev/null; then
        printf '{"ok":false,"code":"invalid_token","message":"Plan token is invalid or already used.","data":{}}\n' > "$_cap_result"
        cat "$_cap_result" 2>/dev/null; rm -rf "$_cap_work"; rm -f "$_cap_result" 2>/dev/null || :; tx_lock_release; return 1
    fi
    if ! "$JQ" -e 'type == "object" and .kind == "plan"' "$_cap_used" >/dev/null 2>&1; then
        rm -f "$_cap_used"; printf '{"ok":false,"code":"invalid_token","message":"Malformed plan token record.","data":{}}\n' > "$_cap_result"
        cat "$_cap_result" 2>/dev/null; rm -rf "$_cap_work"; rm -f "$_cap_result" 2>/dev/null || :; tx_lock_release; return 1
    fi
    _cap_now=$(tx_epoch); case $_cap_now in ''|*[!0-9]*) _cap_now=0;; esac
    _cap_expires=$("$JQ" -r '.expires // 0' "$_cap_used" 2>/dev/null || printf '0')
    _cap_created=$("$JQ" -r '.created // 0' "$_cap_used" 2>/dev/null || printf '0')
    _cap_ttl=$("$JQ" -r '.ttl // 300' "$_cap_used" 2>/dev/null || printf '300')
    case $_cap_expires in ''|*[!0-9]*) _cap_expires=0;; esac
    case $_cap_created in ''|*[!0-9]*) _cap_created=0;; esac
    case $_cap_ttl in ''|*[!0-9]*) _cap_ttl=300;; esac
    if [ "$_cap_now" -ge "$_cap_expires" ] 2>/dev/null || [ "$((_cap_now - _cap_created))" -ge "$_cap_ttl" ] 2>/dev/null; then
        rm -f "$_cap_used"
        tx_fail_pre_mutation expired_token 'Plan token has expired.' '{"remedy":"Create a new plan."}' "$_cap_work" > "$_cap_result" 2>/dev/null || :
        cat "$_cap_result"; rm -f "$_cap_result" 2>/dev/null || :; tx_lock_release; return 1
    fi
    _cap_op=$("$JQ" -r '.operation // ""' "$_cap_used")
    _cap_pkg=$("$JQ" -r '.pkg // ""' "$_cap_used")
    _cap_sid=$("$JQ" -r '.source_id // ""' "$_cap_used")
    _cap_boot=$("$JQ" -r '.boot_id // ""' "$_cap_used")
    _cap_digest=$("$JQ" -r '.state_digest // ""' "$_cap_used")
    cp "$_cap_used" "$_cap_work/record.json" 2>/dev/null || :
    rm -f "$_cap_used"
    if [ "$(current_boot_id)" != "$_cap_boot" ]; then
        tx_fail_pre_mutation stale_plan 'Plan was created in a different boot.' '{"remedy":"Create a new plan."}' "$_cap_work" > "$_cap_result" 2>/dev/null || :
        cat "$_cap_result"; rm -f "$_cap_result" 2>/dev/null || :; tx_lock_release; return 1
    fi
    if ! tx_build_resolver_input "$_cap_op" "$_cap_pkg" "$_cap_sid" "$_cap_work/input.json"; then
        tx_fail_pre_mutation stale_plan 'Installed or source state changed since planning.' '{"remedy":"Create a new plan."}' "$_cap_work" > "$_cap_result" 2>/dev/null || :
        cat "$_cap_result"; rm -f "$_cap_result" 2>/dev/null || :; tx_lock_release; return 1
    fi
    _cap_nowdigest=$(tx_state_digest) || _cap_nowdigest='unknown'
    if [ "$_cap_nowdigest" != "$_cap_digest" ]; then
        _cap_data=$("$JQ" -cn --arg fp "$_cap_nowdigest" '{fingerprint:$fp,remedy:"State drifted since planning; create a new plan."}')
        tx_fail_pre_mutation stale_plan 'Plan is stale because installed state, catalog or pins changed.' "$_cap_data" "$_cap_work" > "$_cap_result" 2>/dev/null || :
        cat "$_cap_result"; rm -f "$_cap_result" 2>/dev/null || :; tx_lock_release; return 1
    fi
    if ! tx_run_resolver "$_cap_work/input.json" "$_cap_work/fresh.json"; then
        tx_fail_pre_mutation stale_plan 'Cannot re-resolve the plan.' '{"remedy":"Create a new plan."}' "$_cap_work" > "$_cap_result" 2>/dev/null || :
        cat "$_cap_result"; rm -f "$_cap_result" 2>/dev/null || :; tx_lock_release; return 1
    fi
    if ! "$JQ" -e --slurpfile rec "$_cap_work/record.json" '
        .ok == true and
        ((.data.steps // []) == ($rec[0].steps // [])) and
        ((.data.requires_reboot // false) == ($rec[0].requires_reboot // false)) and
        ((.data.warnings // []) == ($rec[0].warnings // []))' "$_cap_work/fresh.json" >/dev/null 2>&1; then
        tx_fail_pre_mutation stale_plan 'Plan no longer matches current resolution; create a new plan.' '{"remedy":"Create a new plan."}' "$_cap_work" > "$_cap_result" 2>/dev/null || :
        cat "$_cap_result"; rm -f "$_cap_result" 2>/dev/null || :; tx_lock_release; return 1
    fi
    if [ "$_cap_op" = enable ] && [ -e "$ROOT/state/tweaks-disabled" ]; then
        rm -f "$_cap_used"
        tx_fail_pre_mutation tweaks_disabled 'Tweaks are disabled by rescue.' '{}' "$_cap_work" > "$_cap_result" 2>/dev/null || :
        cat "$_cap_result"; rm -f "$_cap_result" 2>/dev/null || :; tx_lock_release; return 1
    fi
    _cap_rc=0
    tx_apply_execute "$_cap_work/record.json" "$_cap_work/input.json" "$_cap_work/fresh.json" "$_cap_result" structured "$_cap_op" "$_cap_pkg" "$_cap_sid" || _cap_rc=$?
    cat "$_cap_result" 2>/dev/null
    rm -f "$_cap_result" 2>/dev/null || :
    rm -rf "$_cap_work" 2>/dev/null || :
    tx_lock_release
    return "$_cap_rc"
}

tx_legacy_mutation() { # operation pkg source_id
    _tlm_op=$1 _tlm_pkg=$2 _tlm_sid=${3:-}
    if [ -e "$TX_MARKER" ]; then
        fail 'Safe mode: a completed or interrupted transaction requires repair or removal first.'
    fi
    tx_lock_acquire || fail 'Another operation is in progress.'
    _tlm_work=$RUN/tx-legacy-$$
    rm -rf "$_tlm_work"; mkdir -p "$_tlm_work" || { tx_lock_release; fail 'Cannot create transaction workspace.'; }
    if ! tx_build_resolver_input "$_tlm_op" "$_tlm_pkg" "$_tlm_sid" "$_tlm_work/input.json"; then
        rm -rf "$_tlm_work"; tx_lock_release; fail 'Cannot collect installed and catalog state.'
    fi
    if ! tx_run_resolver "$_tlm_work/input.json" "$_tlm_work/result.json"; then
        _tlm_err=$(cat "$_tlm_work/result.json.err" 2>/dev/null | tr '\r\n' '  ')
        rm -rf "$_tlm_work"; tx_lock_release; fail "Resolver failed: ${_tlm_err:-invalid resolver input or helper}"
    fi
    if ! "$JQ" -e '.ok == true' "$_tlm_work/result.json" >/dev/null 2>&1; then
        _tlm_code=$("$JQ" -r '.code // "error"' "$_tlm_work/result.json" 2>/dev/null || printf 'error')
        _tlm_msg=$("$JQ" -r '.message // "Action failed."' "$_tlm_work/result.json" 2>/dev/null || printf 'Action failed.')
        _tlm_data=$("$JQ" -c 'if (.data | type) == "object" then .data else {} end' "$_tlm_work/result.json" 2>/dev/null || printf '{}')
        if [ "$_tlm_code" = confirmation_required ]; then
            tx_emit_result false confirmation_required "$_tlm_msg" "$_tlm_data"
        fi
        rm -rf "$_tlm_work"; tx_lock_release; fail "$_tlm_msg"
    fi
    _tlm_match=$("$JQ" -nr --arg op "$_tlm_op" --arg pkg "$_tlm_pkg" --arg sid "$_tlm_sid" --slurpfile res "$_tlm_work/result.json" '
        ($res[0].data.steps // []) as $steps |
        ($res[0].data.resolution.settings_resets // []) as $resets |
        if ($op == "update") and (($resets | length) > 0) then "resets"
        elif ($steps | length) == 1 then
            $steps[0] as $s |
            if ($s.action == $op) and ($s.pkg == $pkg) and (($sid == "") or ($s.source_id == $sid)) then "ok" else "extra" end
        elif ($steps | length) == 0 and ($op == "enable" or $op == "disable") then "noop"
        else "extra" end' 2>/dev/null || printf 'extra')
    if [ "$_tlm_match" = resets ]; then
        _tlm_msg='Confirmation required: settings were removed or are incompatible and must be reset by an approved plan.'
        _tlm_data=$("$JQ" -c '{steps:(.data.steps // []),requires_reboot:(.data.requires_reboot // false),warnings:(.data.warnings // []),settings_resets:(.data.resolution.settings_resets // [])}' "$_tlm_work/result.json")
        tx_emit_result false confirmation_required "$_tlm_msg" "$_tlm_data"
        rm -rf "$_tlm_work"; tx_lock_release; fail "$_tlm_msg"
    fi
    if [ "$_tlm_match" = extra ]; then
        _tlm_msg='Confirmation required for additional changes. Request and approve a plan first.'
        _tlm_data=$("$JQ" -c '{steps:(.data.steps // []),requires_reboot:(.data.requires_reboot // false),warnings:(.data.warnings // [])}' "$_tlm_work/result.json")
        tx_emit_result false confirmation_required "$_tlm_msg" "$_tlm_data"
        rm -rf "$_tlm_work"; tx_lock_release; fail "$_tlm_msg"
    fi
    _tlm_digest=$(tx_state_digest) || { rm -rf "$_tlm_work"; tx_lock_release; fail 'Cannot compute state digest.'; }
    _tlm_record=$_tlm_work/record.json
    "$JQ" -n --arg operation "$_tlm_op" --arg pkg "$_tlm_pkg" --arg source_id "$_tlm_sid" \
        --arg boot_id "$(current_boot_id)" --arg state_digest "$_tlm_digest" \
        --argjson steps "$("$JQ" -c '.data.steps // []' "$_tlm_work/result.json")" '
        {operation:$operation, pkg:(if $pkg=="" then null else $pkg end),
         source_id:(if $source_id=="" then null else $source_id end),
         boot_id:$boot_id, state_digest:$state_digest, steps:$steps}' > "$_tlm_record" || {
        rm -rf "$_tlm_work"; tx_lock_release; fail 'Cannot record plan.'
    }
    _tlm_out=$_tlm_work/apply.json
    _tlm_rc=0
    tx_apply_execute "$_tlm_record" "$_tlm_work/input.json" "$_tlm_work/result.json" "$_tlm_out" legacy "$_tlm_op" "$_tlm_pkg" "$_tlm_sid" || _tlm_rc=$?
    if [ "$_tlm_rc" != 0 ]; then
        _tlm_msg=$("$JQ" -r '.message // "Action failed."' "$_tlm_out" 2>/dev/null || printf 'Action failed.')
        _tlm_code=$("$JQ" -r '.code // "error"' "$_tlm_out" 2>/dev/null || printf 'error')
        if [ -s "$_tlm_out" ] && [ "$_tlm_code" = confirmation_required ]; then cat "$_tlm_out"; fi
        rm -rf "$_tlm_work" 2>/dev/null || :
        tx_lock_release
        fail "$_tlm_msg"
    fi
    case $_tlm_op in
        install) printf '%s\n' "$("$JQ" -n --arg id "$_tlm_pkg" '{ok:true,id:$id}')" ;;
        update)
            _tlm_new=$("$JQ" -r '.data.steps[0].to_version // ""' "$_tlm_out" 2>/dev/null || :)
            printf '%s\n' "$("$JQ" -n --arg id "$_tlm_pkg" --arg version "$_tlm_new" '{ok:true,id:$id,version:$version}')" ;;
        *) printf '%s\n' "$("$JQ" -n --arg id "$_tlm_pkg" --arg command "$_tlm_op" '{ok:true,id:$id,command:$command}')" ;;
    esac
    rm -rf "$_tlm_work" 2>/dev/null || :
    tx_lock_release
    return 0
}

# Source helper overrides legacy helpers and provides source rows, previews,
# confirmation, normalization, verification and cache handling. It is sourced
# immediately before CLI dispatch so its definitions win.
SOURCES_HELPER=${NACTOPUS_SOURCES_HELPER:-}
if [ -z "$SOURCES_HELPER" ]; then
    if [ -r "$ROOT/daemon/sources.sh" ]; then SOURCES_HELPER=$ROOT/daemon/sources.sh
    elif [ -r "$SCRIPT_DIR/sources.sh" ]; then SOURCES_HELPER=$SCRIPT_DIR/sources.sh
    fi
fi
SOURCES_HELPER_LOADED=0
if [ -n "$SOURCES_HELPER" ] && [ -r "$SOURCES_HELPER" ]; then
    . "$SOURCES_HELPER"
    SOURCES_HELPER_LOADED=1
fi
case ${1:-} in
sources)
    [ $# = 1 ] || fail 'Usage: sources'
    ensure_sources_file
    source_rows ;;

source-preview)
    [ $# = 2 ] || { tx_emit_result false invalid_input 'Usage: source-preview URL' '{}'; printf '%s\n' 'Usage: source-preview URL' >&2; exit 1; }
    source_preview "$2"; exit $? ;;

source-confirm)
    if [ $# = 4 ] && [ "$4" = "--trust-unsigned" ]; then
        NACTOPUS_APPROVE_UNSIGNED=1
        export NACTOPUS_APPROVE_UNSIGNED
        source_confirm "$2" "$3" ''
        exit $?
    fi
    [ $# -ge 3 ] && [ $# -le 4 ] || { tx_emit_result false invalid_input 'Usage: source-confirm URL TOKEN FINGERPRINT|--trust-unsigned' '{}'; printf '%s\n' 'Usage: source-confirm URL TOKEN FINGERPRINT|--trust-unsigned' >&2; exit 1; }
    source_confirm "$2" "$3" "${4:-}"; exit $? ;;

source-add)
    [ $# = 2 ] || [ $# = 3 ] || fail 'Usage: source-add <url> [name]'
    if [ $# = 3 ]; then
        source_add "$2" "$3"
    else
        source_add "$2"
    fi ;;

source-remove)
    [ $# = 2 ] && valid_id "$2" || fail 'Invalid source ID.'
    source_remove "$2" ;;
source-enable)
    [ $# = 2 ] && valid_id "$2" || fail 'Invalid source ID.'
    source_enable "$2" ;;
source-disable)
    [ $# = 2 ] && valid_id "$2" || fail 'Invalid source ID.'
    source_disable "$2" ;;

sync)
    [ $# = 1 ] || fail 'Usage: sync'
    write_progress downloading 20 'Syncing sources...'
    if sources_sync_all; then
        write_progress done 100 'Sources synced.'
    else
        exit 1
    fi ;;

status)
    [ $# = 1 ] || fail 'Usage: status'
    status ;;

snapshot)
    [ $# = 1 ] || fail 'Usage: snapshot'
    snapshot ;;

prepare-launch)
    [ $# = 3 ] || { tx_emit_result false invalid_input 'Usage: prepare-launch TOKEN PACKAGE_ID' '{}'; exit 1; }
    cmd_prepare_launch "$2" "$3"
    exit $? ;;

release-launch)
    [ $# = 2 ] || { tx_emit_result false invalid_input 'Usage: release-launch TOKEN' '{}'; exit 1; }
    cmd_release_launch "$2"
    exit $? ;;

heartbeat-launch)
    [ $# = 2 ] || { tx_emit_result false invalid_input 'Usage: heartbeat-launch TOKEN' '{}'; exit 1; }
    cmd_heartbeat_launch "$2"
    exit $? ;;

prune-launch)
    [ $# = 1 ] || { tx_emit_result false invalid_input 'Usage: prune-launch' '{}'; exit 1; }
    cmd_prune_launch
    exit $? ;;

backup)
    fail 'Backups disabled (minimal NAND).' ;;

check-self-update)
    [ $# = 1 ] || fail 'Usage: check-self-update'
    check_self_update ;;

self-update)
    [ $# = 1 ] || fail 'Usage: self-update'
    do_self_update ;;

fetch-media)
    [ $# -ge 2 ] && [ $# -le 5 ] || fail 'Usage: fetch-media <url1> [url2 ... max 4]'
    shift
    _fm_fetched=$RUN/fm-ok.$$
    _fm_failed=$RUN/fm-fail.$$
    : > "$_fm_fetched"
    : > "$_fm_failed"
    _fm_any_fail=false
    for _fm_u in "$@"; do
        if fetch_media_one "$_fm_u"; then
            printf '%s\n' "$_fm_u" >> "$_fm_fetched"
        else
            printf '%s\n' "$_fm_u" >> "$_fm_failed"
            _fm_any_fail=true
        fi
    done
    _mc=$(read_media_cache_json)
    _ok_val=true; [ "$_fm_any_fail" = true ] && _ok_val=false
    "$JQ" -R 'select(length>0)' "$_fm_fetched" | "$JQ" -s '.' > "$RUN/fm-ok.json.$$" || printf '[]' > "$RUN/fm-ok.json.$$"
    "$JQ" -R 'select(length>0)' "$_fm_failed" | "$JQ" -s '.' > "$RUN/fm-fail.json.$$" || printf '[]' > "$RUN/fm-fail.json.$$"
    "$JQ" -n --argjson ok "$_ok_val" --argjson mc "$_mc" \
        --slurpfile fetched "$RUN/fm-ok.json.$$" \
        --slurpfile failed "$RUN/fm-fail.json.$$" \
        '{ok:$ok,fetched:$fetched[0],failed:$failed[0],media_cache:$mc}'
    rm -f "$_fm_fetched" "$_fm_failed" "$RUN/fm-ok.json.$$" "$RUN/fm-fail.json.$$"
    [ "$_ok_val" = true ] || exit 1 ;;

clear-media)
    [ $# = 1 ] || fail 'Usage: clear-media'
    clear_media
    printf '{"ok":true,"command":"clear-media","media_cache":{}}\n' ;;

fetch-directory)
    [ $# = 1 ] || fail 'Usage: fetch-directory'
    fetch_directory ;;

boot-check-updates)
    [ $# = 1 ] || fail 'Usage: boot-check-updates'
    write_progress downloading 20 'Syncing package sources...'
    _sync_ok=false
    _su_ok=false
    ensure_sources_file
    _fresh=0
    for _sid in $(enabled_ids); do
        _surl=$("$JQ" -r --arg id "$_sid" '.sources[]|select(.id==$id)|.url' "$SOURCES_FILE")
        if sync_one_source "$_sid" "$_surl" >/dev/null 2>&1; then
            _fresh=$((_fresh + 1))
        fi
    done
    if [ "$_fresh" -gt 0 ]; then
        _sync_ok=true
        printf 'true' > "$RUN/online"
    else
        printf 'false' > "$RUN/online"
    fi
    rebuild_merged_cache
    write_progress verifying 70 'Checking Nactopus updates...'
    if check_self_update >/dev/null 2>&1; then
        _su_ok=true
    fi
    _checked=false
    if [ "$_sync_ok" = true ] || [ "$_su_ok" = true ]; then
        : > "$BOOT_CHECKED_MARKER"
        _checked=true
    fi
    write_progress done 100 'Update check complete.'
    "$JQ" -cn \
        --argjson ok "$_checked" \
        --argjson sync_ok "$_sync_ok" \
        --argjson self_update_ok "$_su_ok" \
        --argjson checked "$_checked" \
        '{ok:$ok,sync_ok:$sync_ok,self_update_ok:$self_update_ok,checked:$checked}'
    [ "$_checked" = true ] || exit 1 ;;

boot-init)
    [ $# = 1 ] || fail 'Usage: boot-init'
    if [ -e "$TX_MARKER" ]; then
        : > "$ROOT/state/tweaks-disabled" 2>/dev/null || :
        printf '%s\n' 'Transaction in progress marker found; entering safe mode. Verify repair or removal before clearing the marker.' >&2
        exit 1
    fi
    _cur_bid=$(current_boot_id)
    for _p in "$ROOT"/packages/*; do
        [ -d "$_p" ] || continue
        _id=${_p##*/}; valid_id "$_id" || continue
        [ ! -e "$_p/QUARANTINED" ] || echo "Package $_id is quarantined." >&2
        if [ -e "$_p/REBOOT_PENDING" ]; then
            _saved_bid=''
            [ -r "$_p/REBOOT_PENDING" ] && { IFS= read -r _saved_bid < "$_p/REBOOT_PENDING" || :; }
            _saved_bid=$(printf '%s' "$_saved_bid" | tr -d '[:space:]')
            if [ -n "$_saved_bid" ] && [ "$_saved_bid" != pending ] && [ -n "$_cur_bid" ] && [ "$_saved_bid" != "$_cur_bid" ]; then
                rm -f "$_p/REBOOT_PENDING"
            fi
        fi
    done
    if [ ! -e "$RUN/boot-applied" ] && [ ! -e "$ROOT/state/tweaks-disabled" ]; then
        : > "$RUN/boot-applying"
        for _p in "$ROOT"/packages/*; do
            [ -d "$_p" ] || continue
            _id=${_p##*/}; valid_id "$_id" || continue
            [ ! -e "$_p/QUARANTINED" ] || continue
            [ ! -e "$_p/DISABLED" ] && [ ! -e "$_p/INSTALLING" ] || continue
            if ! run_hook "$_p" "$_id" apply.sh; then
                run_hook "$_p" "$_id" disable.sh 2>/dev/null || :
                quarantine "$_p" boot-failure
                echo "Boot apply failed. Package $_id quarantined." >&2
            fi
        done
        mv -f "$RUN/boot-applying" "$RUN/boot-applied" || fail 'Cannot record boot completion.'
    fi
    printf '{"ok":true,"command":"boot-init"}\n' ;;

install)
    { [ $# = 2 ] || { [ $# = 3 ] && valid_id "$3"; }; } && valid_id "$2" || fail 'Usage: install <id> [source_id]'
    id=$2
    [ ! -e "$ROOT/packages/$id" ] || fail 'Package already installed.'
    tx_legacy_mutation install "$id" "${3:-}" ;;

update)
    [ $# = 2 ] && valid_id "$2" || fail 'Usage: update <id>'
    id=$2; p=$ROOT/packages/$id
    [ -d "$p" ] || fail 'Package is not installed.'
    check_package
    tx_legacy_mutation update "$id" "" ;;

uninstall|enable|disable)
    command=$1; [ $# = 2 ] && valid_id "$2" || fail 'Invalid package ID.'
    id=$2; p=$ROOT/packages/$id; [ -d "$p" ] || fail 'Package is not installed.'
    if [ "$command" = enable ]; then check_package; fi
    if [ "$command" = enable ] && [ -e "$ROOT/state/tweaks-disabled" ]; then
        fail 'Tweaks are disabled by rescue.'
    fi
    tx_legacy_mutation "$command" "$id" "" ;;

apply|get-config|set-config|set-config-json)
    command=$1; [ $# -ge 2 ] && valid_id "$2" || fail 'Invalid package ID.'
    id=$2; p=$ROOT/packages/$id; [ -d "$p" ] || fail 'Package is not installed.'
    case $command in enable|apply) check_package;; esac
    case $command in
        uninstall)
            [ $# = 2 ] || fail 'Usage: uninstall <id>'
            write_progress disabling 40 "Disabling $id..."
            if [ ! -e "$p/DISABLED" ]; then
                run_hook "$p" "$id" disable.sh || fail 'Disable failed; aborting uninstall.'
                : > "$p/DISABLED"
            fi
            write_progress removing 75 "Removing $id..."
            run_hook "$p" "$id" uninstall.sh || fail 'Package uninstall.sh failed.'
            rm -rf "$p" || fail 'Uninstall failed.'
            write_progress done 100 "Uninstalled $id." ;;
        enable)
            [ $# = 2 ] || fail 'Usage: enable <id>'
            [ ! -e "$ROOT/state/tweaks-disabled" ] || fail 'Tweaks are disabled by rescue.'
            if ! run_hook "$p" "$id" enable.sh || ! run_hook "$p" "$id" apply.sh; then
                run_hook "$p" "$id" disable.sh || {
                    quarantine "$p" enable-rollback-failed
                    fail 'Enable rollback failed. Package quarantined.'
                }
                : > "$p/DISABLED"
                fail 'Package enable/apply failed; rolled back to disabled.'
            fi
            rm -f "$p/DISABLED" || fail 'Enable failed.'
            mark_reboot || fail 'Cannot record reboot.' ;;
        disable)
            [ $# = 2 ] || fail 'Usage: disable <id>'
            run_hook "$p" "$id" disable.sh || fail 'Package disable.sh failed.'
            : > "$p/DISABLED" || fail 'Disable failed.'
            rm -f "$p/QUARANTINED" && mark_reboot || fail 'Cannot finish disable.' ;;
        apply)
            [ $# = 2 ] || fail 'Usage: apply <id>'
            [ ! -e "$ROOT/state/tweaks-disabled" ] || fail 'Tweaks are disabled by rescue.'
            [ ! -e "$p/DISABLED" ] || fail 'Package is disabled.'
            run_hook "$p" "$id" apply.sh || fail 'Package apply.sh failed.' ;;
        get-config)
            [ $# = 2 ] || fail 'Usage: get-config <id>'
            if [ -f "$ROOT/config/$id.json" ]; then cat "$ROOT/config/$id.json"; else printf '{}\n'; fi
            exit 0 ;;
        set-config|set-config-json)
            mf=$(manifest_file "$p") || fail 'Installed package missing manifest.'
            cfg=$ROOT/config/$id.json
            [ -f "$cfg" ] || printf '{}\n' > "$cfg"
            if [ "$command" = set-config ]; then
                [ $# = 4 ] || fail 'Usage: set-config <id> <key> <json-value>'
                valid_id "$3" || fail 'Invalid setting key.'
                updates=$("$JQ" -cn --arg k "$3" --argjson v "$4" '{($k): $v}' 2>/dev/null) || fail 'Setting value must be valid JSON.'
            else
                [ $# = 3 ] || fail 'Usage: set-config-json <id> <json-object>'
                updates=$3
            fi
            new_cfg=$(validate_and_merge_config "$mf" "$cfg" "$updates") || fail 'Settings validation failed.'
            _cfg_prev=$STAGE_ROOT/cfg-prev-$id-$$
            trap 'rm -f "$_cfg_prev" "$cfg.$$"' EXIT
            trap 'exit 1' HUP INT TERM
            cp "$cfg" "$_cfg_prev" || fail 'Cannot back up previous config.'
            printf '%s\n' "$new_cfg" > "$cfg.$$" && chmod 644 "$cfg.$$" && mv -f "$cfg.$$" "$cfg" || { rm -f "$cfg.$$" "$_cfg_prev"; fail 'Cannot save config.'; }
            if [ ! -e "$p/QUARANTINED" ] && [ ! -e "$p/INSTALLING" ] && [ ! -e "$p/DISABLED" ] && [ ! -e "$ROOT/state/tweaks-disabled" ]; then
                if ! run_hook "$p" "$id" apply.sh; then
                    if ! cp "$_cfg_prev" "$cfg.$$" || ! chmod 644 "$cfg.$$" || ! mv -f "$cfg.$$" "$cfg" || ! run_hook "$p" "$id" apply.sh; then
                        rm -f "$_cfg_prev" "$cfg.$$"
                        quarantine "$p" config-rollback-failed
                        fail 'Config rollback failed. Package quarantined.'
                    fi
                    rm -f "$_cfg_prev"
                    fail 'Package apply.sh failed; restored previous settings.'
                fi
                mark_reboot || { rm -f "$_cfg_prev"; fail 'Cannot record reboot.'; }
            fi
            rm -f "$_cfg_prev"
            trap - EXIT HUP INT TERM ;;
    esac
    "$JQ" -n --arg id "$id" --arg command "$command" '{ok:true,id:$id,command:$command}' ;;

plan)
    shift
    cmd_plan "$@"
    exit $? ;;

apply-plan)
    shift
    cmd_apply_plan "$@"
    exit $? ;;

*) fail 'Unknown command.';;
esac
