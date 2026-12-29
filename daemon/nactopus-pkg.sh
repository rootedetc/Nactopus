#!/bin/sh
# Nactopus package engine. stdout is JSON; diagnostics go to stderr.
# Compatible with POSIX /bin/sh (BusyBox 1.21.1) and jq >= 1.5.
umask 077
LC_ALL=C
export LC_ALL

ROOT=${NACTOPUS_ROOT:-/opt/nactopus}
RUN=${NACTOPUS_RUN:-/tmp/nactopus}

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

NACTOPUS_VERSION=$(read_version)
INDEX_URL=${NACTOPUS_INDEX_URL:-https://raw.githubusercontent.com/rootedetc/nactopus-official-repo/main/index.json}
SELF_UPDATE_URL=${NACTOPUS_SELF_UPDATE_URL:-https://github.com/rootedetc/Nactopus/releases/latest/download/nactopus-release.json}
JQ=${NACTOPUS_JQ:-$ROOT/bin/jq}
[ -x "$JQ" ] || JQ=$(command -v jq 2>/dev/null)

fail() { printf '%s\n' "$*" >&2; exit 1; }
[ -n "$JQ" ] || fail 'jq is required: install /opt/nactopus/bin/jq.'

for path in "$RUN" "$RUN/req" "$RUN/broken" "$RUN/cache" "$RUN/cache/sources" "$RUN/stage" "$RUN/img"; do
    [ ! -L "$path" ] || fail 'Unsafe runtime symlink.'
done
# Minimal NAND: only persistent package/config/state/etc live under $ROOT.
# All volatile caches, staging, progress, queue, and media live in RAM ($RUN).
mkdir -p "$ROOT/packages" "$ROOT/config" "$ROOT/state" "$ROOT/etc" \
    "$RUN" "$RUN/cache/sources" "$RUN/stage" "$RUN/img" || fail 'Cannot create storage directories.'

chmod 755 "$ROOT" "$ROOT/packages" && chmod 700 "$ROOT/config" "$ROOT/state" || fail 'Cannot secure storage.'
chmod 755 "$RUN" "$RUN/img" 2>/dev/null || :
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
BOOT_CHECKED_MARKER=$RUN/boot-update-checked
PROMPT_DISMISSED_MARKER=$RUN/update-prompt-dismissed
MEDIA_MAX_BYTES=2097152
MEDIA_MAX_FILES=8

write_progress() {
    [ -n "${NACTOPUS_JOB_ID:-}" ] || return 0
    _wp_phase=$1 _wp_pct=$2 _wp_detail=$3
    case $_wp_pct in ''|*[!0-9]*) _wp_pct=0 ;; esac
    "$JQ" -cn \
        --arg id "${NACTOPUS_JOB_ID:-}" \
        --arg action "${NACTOPUS_JOB_ACTION:-}" \
        --arg pkg "${NACTOPUS_JOB_PACKAGE:-}" \
        --arg sid "${NACTOPUS_JOB_SOURCE_ID:-}" \
        --arg phase "$_wp_phase" \
        --argjson pct "$_wp_pct" \
        --arg detail "$_wp_detail" \
        '{id:$id,action:$action,package:$pkg,source_id:$sid,phase:$phase,percent:$pct,detail:$detail}' \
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
    printf '%s' "$1" | "$JQ" -Rse 'test("^[0-9]+\\.[0-9]+\\.[0-9]+\\z")' >/dev/null 2>&1
}

# Compare two semantic versions X.Y.Z numerically: returns 0 if $1 > $2
ver_gt() {
    _a=$1 _b=$2
    valid_semver "$_a" && valid_semver "$_b" || return 1
    _a1=${_a%%.*}; _ar=${_a#*.}; _a2=${_ar%%.*}; _a3=${_ar#*.}
    _b1=${_b%%.*}; _br=${_b#*.}; _b2=${_br%%.*}; _b3=${_br#*.}
    [ "$_a1" -gt "$_b1" ] 2>/dev/null && return 0
    [ "$_a1" -lt "$_b1" ] 2>/dev/null && return 1
    [ "$_a2" -gt "$_b2" ] 2>/dev/null && return 0
    [ "$_a2" -lt "$_b2" ] 2>/dev/null && return 1
    [ "$_a3" -gt "$_b3" ] 2>/dev/null && return 0
    return 1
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
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | cut -d ' ' -f1
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | cut -d ' ' -f1
    elif command -v openssl >/dev/null 2>&1; then
        openssl dgst -sha256 "$1" | sed 's/^.*= //'
    else
        fail 'No SHA-256 tool available.'
    fi
}

sha256_str() {
    if command -v sha256sum >/dev/null 2>&1; then
        printf '%s' "$1" | sha256sum | cut -d ' ' -f1
    elif command -v shasum >/dev/null 2>&1; then
        printf '%s' "$1" | shasum -a 256 | cut -d ' ' -f1
    elif command -v openssl >/dev/null 2>&1; then
        printf '%s' "$1" | openssl dgst -sha256 | sed 's/^.*= //'
    else
        fail 'No SHA-256 tool available.'
    fi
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
        _curl=$(command -v curl 2>/dev/null)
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

save_sources() {
    "$JQ" -e "$@" > "$SOURCES_FILE.$$" && chmod 644 "$SOURCES_FILE.$$" &&
        mv -f "$SOURCES_FILE.$$" "$SOURCES_FILE" || fail 'Cannot save sources.'
}

ensure_sources_file() {
    mkdir -p "$ROOT/etc" "$SOURCES_CACHE" || fail 'Cannot create source directories.'
    if [ ! -e "$SOURCES_FILE" ]; then
        save_sources -n --arg url "$INDEX_URL" '{schema_version:1,sources:[
            {id:"official",name:"Official Nactopus Repository",url:$url,official:true,verified:true,enabled:true}]}'
    fi
    [ -e "$SOURCES_STATUS" ] || printf '{}\n' > "$SOURCES_STATUS" || fail 'Cannot initialize source status.'
    "$JQ" -se 'length==1 and (.[0] | .schema_version==1 and (.sources|type=="array") and
        all(.sources[]; (.id|test("^[a-z][a-z0-9_]{0,63}\\z")) and
            (.official == (.id=="official")) and (.enabled|type=="boolean") and
            (.url|type=="string") and (.name|type=="string")) and
        ([.sources[].id]|length==(unique|length)))' "$SOURCES_FILE" >/dev/null || fail 'Invalid sources file.'
}

normalize_source_url() {
    "$JQ" -ner --arg u "$1" '
        $u | gsub("\\A[ \\r]+|[ \\r]+\\z";"") |
        select(test("\\Ahttps://[^/?#]") and (test("[[:space:][:cntrl:]]")|not)) |
        if test("\\Ahttps://github\\.com/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+/?\\z")
        then "https://raw.githubusercontent.com/" + (split("/")[3:5]|join("/")) + "/main/index.json"
        else . end'
}

# Removed sources can still own installed packages. Reserve their IDs for
# the original URL so a different URL with the same slug cannot take over.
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
        else . end | ascii_downcase | gsub("[^a-z0-9]+";"_") | gsub("^_|_$";"") |
        if test("^[a-z]") and .!="official" then . else "src_"+. end | .[0:56]') || return 1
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

verify_index_sig() {
    _key=$(source_key_file "$1")
    [ -n "$_key" ] || return 0
    fetch "$3.sig" "$2.sig" &&
        openssl dgst -sha256 -verify "$_key" -signature "$2.sig" "$2" >/dev/null 2>&1
    _verified=$?
    rm -f "$2.sig"
    return "$_verified"
}

record_status() {
    "$JQ" --arg id "$1" --arg status "$2" --arg msg "$3" --argjson now "$(date +%s)" '
        if $status=="remove" then del(.[$id])
        else .[$id]={status:$status,error:$msg,last_sync:
            (if $status=="synced" then $now else (.[$id].last_sync // 0) end)} end
    ' "$SOURCES_STATUS" > "$SOURCES_STATUS.$$" &&
        mv -f "$SOURCES_STATUS.$$" "$SOURCES_STATUS" || fail 'Cannot save source status.'
}

sync_one_source() {
    _temp=$SOURCES_CACHE/$1.tmp.$$
    _cache=$SOURCES_CACHE/$1.json
    if ! _normalized=$(normalize_source_url "$2") || ! fetch "$_normalized" "$_temp"; then
        _reason='Download failed.'
    elif ! index_ok "$_temp"; then
        _reason='Invalid catalog.'
    elif ! verify_index_sig "$1" "$_temp" "$_normalized"; then
        _reason='Catalog signature verification failed.'
    else
        mv -f "$_temp" "$_cache" || fail 'Cannot save index.'
        record_status "$1" synced ''
        return 0
    fi
    rm -f "$_temp"
    _status=error
    index_ok "$_cache" && _status=stale
    record_status "$1" "$_status" "$_reason"
    printf '%s: %s\n' "$1" "$_reason" >&2
    return 1
}

enabled_ids() {
    "$JQ" -r '.sources | (map(select(.official)) + map(select(.official|not)))[] |
        select(.enabled) | .id' "$SOURCES_FILE"
}

# Stream one object per package. Keep large package arrays out of argv.
source_rows() {
    for _sid in "$@"; do
        _file=$SOURCES_CACHE/$_sid.json
        index_ok "$_file" || continue
        "$JQ" -c --arg id "$_sid" --slurpfile cfg "$SOURCES_FILE" '
            ($cfg[0].sources[] | select(.id==$id)) as $s |
            .packages[] + {source_id:$id,source_name:$s.name,official:$s.official,verified:($s.official==true)}
        ' "$_file" || return 1
    done
}

list_sources() {
    for _sid in $("$JQ" -r '.sources[].id' "$SOURCES_FILE"); do
        _file=$SOURCES_CACHE/$_sid.json
        index_ok "$_file" || continue
        "$JQ" -c --arg id "$_sid" '{id:$id,package_count:(.packages|length),
            description:(.repo.description|if type=="string" then . else "" end)}' "$_file" || return 1
    done > "$RUN/rows.$$" || return 1
    "$JQ" --slurpfile rows "$RUN/rows.$$" --slurpfile state "$SOURCES_STATUS" '
        ($rows|map({(.id):.})|add // {}) as $cache |
        [.sources[] | .id as $id | $state[0][$id] as $st |
         . + {verified:(.official==true),
              status:(if .enabled then ($st.status // "never") else "disabled" end),
              error:($st.error // ""),last_sync:($st.last_sync // 0),
              description:($cache[$id].description // ""),package_count:($cache[$id].package_count // 0)}]
    ' "$SOURCES_FILE"
    _result=$?
    rm -f "$RUN/rows.$$"
    return "$_result"
}

merged_catalog() {
    source_rows $(enabled_ids) > "$RUN/rows.$$" || return 1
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
            {source_id,source_name,official,verified:(.official==true)} else {source_id:"official",source_name:"Official Nactopus Repository",official:true,verified:true} end' "$1/metadata.json"
    else
        printf '%s\n' '{"source_id":"official","source_name":"Official Nactopus Repository","official":true,"verified":true}'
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

run_hook() {
    _p=$1 _id=$2 _hook=$3
    [ -f "$_p/$_hook" ] && [ ! -L "$_p/$_hook" ] || {
        printf 'Package missing hook: %s\n' "$_hook" >&2
        return 1
    }
    _t=${NACTOPUS_HOOK_TIMEOUT:-60}
    case $_t in
        ''|*[!0-9]*|0) _t=60 ;;
    esac
    _copy=$RUN/hook-config.$$
    cp "$ROOT/config/$_id.json" "$_copy" && chmod 444 "$_copy" || return 1
    _session=''
    command -v setsid >/dev/null 2>&1 && _session=setsid
    (cd "$_p" && export NACTOPUS_CONFIG="$_copy" && exec $_session sh "./$_hook") >&2 &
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

    # Conflicts check (both directions, skipping self for update)
    for _p in "$ROOT"/packages/*; do
        [ -d "$_p" ] || continue
        _other=${_p##*/}
        [ "$_other" != "$_id" ] || continue
        "$JQ" -e --arg id "$_id" --arg other "$_other" '
            [.packages[] | select(
                (.id == $id and ((.conflicts // []) | index($other) != null)) or
                (.id == $other and ((.conflicts // []) | index($id) != null))
            )] | length == 0
        ' "$_index" >/dev/null || fail "Package conflicts with $_other."
        _omf=$(manifest_file "$_p" 2>/dev/null) || _omf=''
        if [ -n "$_omf" ]; then
            "$JQ" -e --arg id "$_id" '(.conflicts // []) | index($id) == null' "$_omf" >/dev/null || fail "Package conflicts with $_other."
        fi
    done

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
        ((.icon_url // null) == ($c.icon_url // null))
    ' "$_work/content/manifest.json" >/dev/null || fail 'Embedded manifest.json does not match catalog entry.'

    # Verify settings_schema defaults are valid
    schema_defaults "$_work/content/manifest.json" > "$_work/defaults.json" || fail 'Invalid settings_schema in manifest.json.'

    # Compute and verify payload_sha256
    _expected_payload=$("$JQ" -r '.sha256' "$_work/content/manifest.json")
    _actual_payload=$(compute_payload_sha256 "$_work/content")
    [ "$_actual_payload" = "$_expected_payload" ] || fail 'Payload SHA-256 mismatch.'
    write_progress verifying 75 "Verified $_id payload."

    "$JQ" --arg sid "$sid" --slurpfile cfg "$SOURCES_FILE" '
        ($cfg[0].sources[] | select(.id==$sid)) as $s |
        . + {source_id:$sid,source_name:$s.name,source_url:$s.url,official:$s.official}
    ' "$_work/catalog-entry.json" > "$_work/content/metadata.json" || fail 'Cannot save metadata.'
    STAGED_DIR=$_work/content
    touch "$STAGED_DIR/DISABLED" "$STAGED_DIR/INSTALLING" &&
        chmod 755 "$STAGED_DIR" && chmod -R a+rX "$STAGED_DIR/payload" || fail 'Cannot prepare staged package.'
}

self_update_key_file() {
    if [ -r "$ROOT/etc/self-update.pub" ]; then
        printf '%s' "$ROOT/etc/self-update.pub"
    elif [ -r "$ROOT/etc/publisher.pub" ]; then
        printf '%s' "$ROOT/etc/publisher.pub"
    fi
}

verify_self_update_sig() {
    _su_file=$1 _su_url=$2
    _su_key=$(self_update_key_file)
    [ -n "$_su_key" ] || return 0
    fetch "${_su_url}.sig" "${_su_file}.sig" 65536 30 &&
        openssl dgst -sha256 -verify "$_su_key" -signature "${_su_file}.sig" "$_su_file" >/dev/null 2>&1
    _su_vrc=$?
    rm -f "${_su_file}.sig"
    return "$_su_vrc"
}

validate_self_update_manifest() {
    [ -r "$1" ] && "$JQ" -se '
        def valid_https: type == "string" and test("\\Ahttps://[^/?#]") and (test("[[:space:][:cntrl:]]") | not);
        length == 1 and (.[0] |
            type == "object" and
            .schema_version == 1 and
            (.version | type == "string" and test("^[0-9]+\\.[0-9]+\\.[0-9]+\\z")) and
            (.firmware | type == "array" and length > 0 and all(type == "string" and length > 0)) and
            (.url | valid_https) and
            (.sha256 | type == "string" and length == 64 and test("^[0-9a-f]{64}\\z")) and
            ((has("changelog") | not) or (.changelog == null) or (.changelog | type == "string")) and
            ((has("requires_reboot") | not) or (.requires_reboot == null) or (.requires_reboot | type == "boolean"))
        )' "$1" >/dev/null 2>&1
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
            checked: false,
            applied_version: "",
            error: ""
        }'
    fi
}

save_self_update_status() {
    _su_cur=$1 _su_avail=$2 _su_ver=$3 _su_cl=$4 _su_reb=$5 _su_chk=$6 _su_app=$7 _su_err=$8
    "$JQ" -cn \
        --arg cur "$_su_cur" \
        --argjson avail "$_su_avail" \
        --arg ver "$_su_ver" \
        --arg cl "$_su_cl" \
        --argjson reb "$_su_reb" \
        --argjson chk "$_su_chk" \
        --arg app "$_su_app" \
        --arg err "$_su_err" \
        '{
            current_version: $cur,
            available: $avail,
            version: $ver,
            changelog: $cl,
            requires_reboot: $reb,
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
    rm -f "$_tmp_m"
    _avail=false
    if ver_gt "$_mver" "$_cur_ver"; then
        _avail=true
    fi
    save_self_update_status "$_cur_ver" "$_avail" "$_mver" "$_mcl" "$_mreb" true "$_prev_app" ''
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

    ver_gt "$_mver" "$_cur_ver" || fail 'Nactopus is already at the latest version.'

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
    # packages/*, config/*, state/*, and anything not explicitly permitted.
    while IFS= read -r _name; do
        case $_name in *//*|*..*|*\\*) fail 'Unsafe self-update archive path.' ;; esac
        _name=${_name#./}
        _name=${_name%/}
        case $_name in
            ''|.|.*|*/.*) fail 'Unsafe self-update archive path.' ;;
            VERSION|ui|ui/*|daemon|daemon/nactopusd.sh|daemon/nactopus-pkg.sh|etc|etc/ca-bundle.crt|bin|bin/curl|bin/jq) ;;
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

    # Syntax-check updated daemon scripts before swapping anything
    for _shf in daemon/nactopusd.sh daemon/nactopus-pkg.sh; do
        if [ -f "$_su_work/content/$_shf" ]; then
            sh -n "$_su_work/content/$_shf" || fail "Self-update script syntax check failed: $_shf"
        fi
    done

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
    if command -v hexdump >/dev/null 2>&1; then
        _hex=$(dd if="$_f" bs=1 count=12 2>/dev/null | hexdump -ve '1/1 "%02x"' 2>/dev/null) || :
    fi
    if [ -z "$_hex" ] && command -v od >/dev/null 2>&1; then
        _hex=$(dd if="$_f" bs=1 count=12 2>/dev/null | od -An -tx1 2>/dev/null | tr -d ' \t\r\n')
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
snapshot() {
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
    list_sources > "$_sources_file" || return 1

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
        _cat_ver=$("$JQ" -r --argjson origin "$_origin" --arg id "$_id" '.packages[] | select(.source_id==$origin.source_id and .id == $id and .example != true) | .version // empty' "$_cat_file" 2>/dev/null | head -n 1)
        _upd=false
        if [ -n "$_cat_ver" ] && ver_gt "$_cat_ver" "$_cur_ver"; then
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
        "$JQ" -c \
            --argjson enabled "$_enabled" \
            --argjson q "$_q" \
            --argjson reboot "$_reboot" \
            --argjson upd "$_upd" \
            --arg cat_ver "$_cat_ver" \
            --argjson sv "$_sv" \
            --arg icon_ov "$_icon_ov" \
            --argjson origin "$_origin" '. + $origin + {installed:true, quarantined:$q, enabled:$enabled, reboot_needed:$reboot, update_available:$upd, latest_version:(if $upd and $cat_ver != "" then $cat_ver else .version end), settings_values:$sv} + (if $icon_ov != "" then {icon:$icon_ov} else {} end)' \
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
            if $imap[$c.id].source_id == $c.source_id then
                $c + {
                    installed: true, quarantined:$imap[$c.id].quarantined,
                    enabled: $imap[$c.id].enabled,
                    reboot_needed: $imap[$c.id].reboot_needed,
                    update_available: $imap[$c.id].update_available,
                    settings_values: $imap[$c.id].settings_values
                } + (if ($imap[$c.id].icon // "") != "" then {icon: $imap[$c.id].icon} else {} end)
            else
                $c + {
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
                    changelog: $su.changelog
                },
                package_updates: $pkg_updates,
                total_count: $total_updates
            },
            media_cache: $media_cache,
            sources: $sources[0],
            catalog: ($enriched_cat | map(compatibility)),
            installed: ($inst | map(compatibility))
        }
        '
    _rc=$?
    rm -f "$_sources_file" "$_cat_file" "$_inst_file"
    return "$_rc"
}

case ${1:-} in
sources)
    [ $# = 1 ] || fail 'Usage: sources'
    ensure_sources_file
    list_sources ;;

source-add)
    [ $# = 2 ] || [ $# = 3 ] || fail 'Usage: source-add <url> [name]'
    ensure_sources_file
    url=$(normalize_source_url "$2") || fail 'Invalid HTTPS source URL.'
    "$JQ" -e --arg url "$url" 'all(.sources[]; .url!=$url)' "$SOURCES_FILE" >/dev/null || fail 'Duplicate source URL.'
    sid=$(derive_source_id "$url") || fail 'Cannot derive source ID.'
    if ! sync_one_source "$sid" "$url"; then
        record_status "$sid" remove ''
        exit 1
    fi
    name=${3:-}
    if [ -z "$name" ]; then
        name=$("$JQ" -r --arg fallback "$sid" '.repo.name | if type=="string" and length>0 then . else $fallback end' "$SOURCES_CACHE/$sid.json")
    fi
    save_sources --arg id "$sid" --arg name "$name" --arg url "$url" \
        '.sources += [{id:$id,name:$name,url:$url,official:false,verified:false,enabled:true}]' "$SOURCES_FILE"
    rebuild_merged_cache
    "$JQ" -n --arg id "$sid" --arg name "$name" --arg url "$url" '{ok:true,source_id:$id,name:$name,url:$url}' ;;

source-remove|source-enable|source-disable)
    [ $# = 2 ] && valid_id "$2" || fail 'Invalid source ID.'
    ensure_sources_file
    "$JQ" -e --arg id "$2" 'any(.sources[]; .id==$id)' "$SOURCES_FILE" >/dev/null || fail 'Unknown source.'
    if [ "$1" = source-remove ]; then
        [ "$2" != official ] || fail 'Cannot remove official source.'
        save_sources --arg id "$2" 'del(.sources[] | select(.id==$id))' "$SOURCES_FILE"
        rm -f "$SOURCES_CACHE/$2.json" || fail 'Cannot remove source cache.'
        record_status "$2" remove ''
    else
        save_sources --arg id "$2" --arg cmd "$1" '(.sources[]|select(.id==$id)).enabled=($cmd=="source-enable")' "$SOURCES_FILE"
    fi
    rebuild_merged_cache
    "$JQ" -n --arg id "$2" --arg cmd "$1" '{ok:true,source_id:$id,command:$cmd}' ;;

sync)
    [ $# = 1 ] || fail 'Usage: sync'
    write_progress downloading 20 'Syncing sources...'
    ensure_sources_file
    fresh_count=0 valid_count=0 rejected=false
    for sid in $(enabled_ids); do
        url=$("$JQ" -r --arg id "$sid" '.sources[]|select(.id==$id)|.url' "$SOURCES_FILE")
        if sync_one_source "$sid" "$url"; then
            fresh_count=$((fresh_count+1))
        else
            [ "$_reason" = 'Download failed.' ] || rejected=true
            [ "$_status" = stale ] || continue
        fi
        valid_count=$((valid_count+1))
    done
    online=false
    [ "$fresh_count" -eq 0 ] || online=true
    printf '%s' "$online" > "$RUN/online"
    rebuild_merged_cache
    write_progress done 100 'Sources synced.'
    [ "$valid_count" -gt 0 ] || fail 'Offline and no valid cached index is available.'
    [ "$online" = true ] || [ "$rejected" = false ] || fail 'Catalog verification failed. Previous cache retained.'
    cat "$MERGED_CACHE" ;;

status)
    [ $# = 1 ] || fail 'Usage: status'
    status ;;

snapshot)
    [ $# = 1 ] || fail 'Usage: snapshot'
    snapshot ;;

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
    select_index "$id" "${3:-}"
    work=$STAGE_ROOT/install-$$; mkdir -p "$work" || fail 'Cannot create staging directory.'
    trap 'rm -rf "$work"' EXIT
    trap 'exit 1' HUP INT TERM
    stage_and_verify "$id" "$index" "$work"
    write_progress installing 85 "Installing $id..."
    mv "$STAGED_DIR" "$ROOT/packages/$id" || fail 'Cannot install package.'
    cfg=$ROOT/config/$id.json
    if [ ! -f "$cfg" ]; then
        cp "$work/defaults.json" "$cfg.$$" && chmod 644 "$cfg.$$" && mv -f "$cfg.$$" "$cfg" || fail 'Cannot initialize package config.'
    fi
    if ! run_hook "$ROOT/packages/$id" "$id" install.sh; then
        rm -rf "$ROOT/packages/$id"
        fail 'Package install.sh hook failed.'
    fi
    rm -f "$ROOT/packages/$id/INSTALLING" || fail 'Cannot finish install.'
    write_progress done 100 "Installed $id."
    "$JQ" -n --arg id "$id" '{ok:true,id:$id}' ;;

update)
    [ $# = 2 ] && valid_id "$2" || fail 'Usage: update <id>'
    id=$2; p=$ROOT/packages/$id
    [ -d "$p" ] || fail 'Package is not installed.'
    check_package
    origin=$(installed_source "$p") || fail 'Invalid installed metadata.'
    recorded=$(printf '%s' "$origin" | "$JQ" -er '.source_id | strings') || fail 'Invalid installed source.'
    valid_id "$recorded" || fail 'Invalid installed source.'
    select_index "$id" "$recorded"
    old_mf=$(manifest_file "$p") || fail 'Installed package missing manifest.'
    old_ver=$("$JQ" -r '.version // "0.0.0"' "$old_mf")
    new_ver=$("$JQ" -r --arg id "$id" '.packages[] | select(.id == $id) | .version // "0.0.0"' "$index")
    ver_gt "$new_ver" "$old_ver" || fail 'Package is already at the latest version.'
    work=$STAGE_ROOT/update-$$
    prev=$STAGE_ROOT/update-prev-$id-$$
    rm -rf "$work" "$prev"
    mkdir -p "$work" || fail 'Cannot create staging directory.'
    trap 'rm -rf "$work" "$prev"' EXIT
    trap 'exit 1' HUP INT TERM
    stage_and_verify "$id" "$index" "$work"
    cfg=$ROOT/config/$id.json
    was_enabled=false; [ ! -e "$p/DISABLED" ] && was_enabled=true
    old_settings='{}'
    if [ -f "$cfg" ]; then
        old_settings=$(cat "$cfg") || fail 'Cannot read old settings.'
    fi
    validate_and_merge_config "$STAGED_DIR/manifest.json" "$work/defaults.json" "$old_settings" true > "$work/migrated" ||
        fail 'Cannot migrate settings.'
    write_progress installing 85 "Updating $id to $new_ver..."
    mkdir -p "$prev" || fail 'Cannot prepare RAM recovery directory.'
    [ ! -f "$cfg" ] || cp "$cfg" "$prev/config.json" || fail 'Cannot preserve old settings.'
    if [ "$was_enabled" = true ]; then
        run_hook "$p" "$id" disable.sh || fail 'Cannot disable existing package before update.'
    fi
    mv "$p" "$prev/package" || fail 'Cannot preserve old package.'
    rollback_update() {
        _failed=false
        if [ -d "$p" ]; then
            [ -e "$p/INSTALLING" ] || run_hook "$p" "$id" disable.sh || _failed=true
            rm -rf "$p" || _failed=true
        fi
        if [ -f "$prev/config.json" ]; then
            cp "$prev/config.json" "$cfg.$$" && chmod 644 "$cfg.$$" && mv -f "$cfg.$$" "$cfg" || _failed=true
        else
            rm -f "$cfg" || _failed=true
        fi
        [ ! -e "$p" ] && touch "$prev/package/DISABLED" && mv "$prev/package" "$p" || _failed=true
        if [ "$_failed" = false ] && [ "$was_enabled" = true ] && [ ! -e "$ROOT/state/tweaks-disabled" ]; then
            run_hook "$p" "$id" enable.sh && run_hook "$p" "$id" apply.sh && rm -f "$p/DISABLED" || _failed=true
        fi
        # Minimal NAND + zero leftover staging: always remove RAM recovery dir.
        rm -rf "$prev" "$work"
        if [ "$_failed" = true ]; then
            [ -d "$p" ] || mkdir "$p"
            quarantine "$p" update-rollback-failed
            fail 'Update rollback failed. Package quarantined.'
        fi
        fail 'Update failed. Previous version restored.'
    }
    mv "$STAGED_DIR" "$p" &&
        cp "$work/migrated" "$cfg.$$" && chmod 644 "$cfg.$$" && mv -f "$cfg.$$" "$cfg" &&
        run_hook "$p" "$id" install.sh && rm -f "$p/INSTALLING" || rollback_update
    if [ "$was_enabled" = true ] && [ ! -e "$ROOT/state/tweaks-disabled" ]; then
        run_hook "$p" "$id" enable.sh && run_hook "$p" "$id" apply.sh && rm -f "$p/DISABLED" || rollback_update
    fi
    mark_reboot || rollback_update
    rm -rf "$prev" "$work" || fail 'Cannot clean recovery directory.'
    write_progress done 100 "Updated $id to $new_ver."
    "$JQ" -n --arg id "$id" --arg version "$new_ver" '{ok:true,id:$id,version:$version}' ;;

uninstall|enable|disable|apply|get-config|set-config|set-config-json)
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

*) fail 'Unknown command.';;
esac
