#!/bin/sh
# Nactopus package engine. stdout is JSON; diagnostics go to stderr.
# Compatible with POSIX /bin/sh (BusyBox 1.21.1) and jq >= 1.5.
umask 077
LC_ALL=C
export LC_ALL

NACTOPUS_VERSION=${NACTOPUS_VERSION:-0.1.0}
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

INDEX_URL=${NACTOPUS_INDEX_URL:-https://raw.githubusercontent.com/rootedetc/nactopus-official-repo/main/index.json}
JQ=${NACTOPUS_JQ:-$ROOT/bin/jq}
[ -x "$JQ" ] || JQ=$(command -v jq 2>/dev/null)

fail() { printf '%s\n' "$*" >&2; exit 1; }
[ -n "$JQ" ] || fail 'jq is required: install /opt/nactopus/bin/jq.'

for path in "$RUN" "$RUN/req" "$RUN/broken"; do
    [ ! -L "$path" ] || fail 'Unsafe runtime symlink.'
done
mkdir -p "$ROOT/cache" "$ROOT/packages" "$ROOT/backups" "$ROOT/config" "$ROOT/state" "$RUN" || fail 'Cannot create storage directories.'

chmod 755 "$ROOT" "$ROOT/packages" && chmod 700 "$ROOT/config" "$ROOT/backups" "$ROOT/cache" "$ROOT/state" || fail 'Cannot secure storage.'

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

# Compare two semantic versions X.Y.Z numerically: returns 0 if $1 > $2
ver_gt() {
    _a=$1 _b=$2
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
    _url=$1 _dest=$2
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
        "$_curl" -gfLsS --max-filesize "${NACTOPUS_MAX_DOWNLOAD_BYTES:-33554432}" --connect-timeout 10 --max-time 120 --proto '=https' --cacert "$ROOT/etc/ca-bundle.crt" -o "$_dest" "$_url"
    else
        "$_curl" -gfLsS --max-filesize "${NACTOPUS_MAX_DOWNLOAD_BYTES:-33554432}" --connect-timeout 10 --max-time 120 --proto '=https' -o "$_dest" "$_url"
    fi
}

index_ok() {
    [ -r "$1" ] && "$JQ" -se 'length == 1 and (.[0] |
        type == "object" and .schema_version == 1 and (.packages | type == "array") and
        ((has("repo")|not) or (.repo|type=="object")) and
        all(.packages[]; .id | type == "string" and test("^[a-z][a-z0-9_]{0,63}$")) and
        ([.packages[].id] | length == (unique | length)))' "$1" >/dev/null 2>&1
}

SOURCES_FILE=$ROOT/etc/sources.json
SOURCES_CACHE=$ROOT/cache/sources
SOURCES_STATUS=$ROOT/state/sources-status.json

save_sources() {
    "$JQ" -e "$@" > "$SOURCES_FILE.$$" && chmod 644 "$SOURCES_FILE.$$" &&
        mv -f "$SOURCES_FILE.$$" "$SOURCES_FILE" || fail 'Cannot save sources.'
}

ensure_sources_file() {
    mkdir -p "$ROOT/etc" "$SOURCES_CACHE" || fail 'Cannot create source directories.'
    if [ ! -e "$SOURCES_FILE" ]; then
        save_sources -n --arg url "$INDEX_URL" '{schema_version:1,sources:[
            {id:"official",name:"Official Nactopus Repository",url:$url,official:true,verified:true,enabled:true}]}'
        # Migrate only untagged single-repository catalogs, never a merged view.
        if [ ! -e "$SOURCES_CACHE/official.json" ] && index_ok "$ROOT/cache/index.json" &&
            "$JQ" -e 'all(.packages[]; has("source_id")|not)' "$ROOT/cache/index.json" >/dev/null; then
            cp "$ROOT/cache/index.json" "$SOURCES_CACHE/official.json" || fail 'Cannot migrate catalog.'
        fi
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
    merged_catalog > "$ROOT/cache/index.$$" &&
        mv -f "$ROOT/cache/index.$$" "$ROOT/cache/index.json" || fail 'Cannot publish catalog.'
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
    _copy=$ROOT/cache/hook-config.$$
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
                (ps -A -o pid,ppid 2>/dev/null || ps -o pid,ppid) > "$RUN/hook-ps.$$"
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

    fetch "$_url" "$_work/archive.tar.gz" || fail 'Download failed; check TLS, CA bundle, clock and connectivity.'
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

    mkdir "$_work/content" || fail 'Cannot stage package.'
    tar -xf "$_work/archive.tar" -C "$_work/content" || fail 'Extraction failed.'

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

    # Extract catalog entry and compare against embedded manifest.json
    "$JQ" --arg id "$_id" '.packages[] | select(.id == $id)' "$_index" > "$_work/catalog-entry.json" || fail 'Cannot extract catalog entry.'
    "$JQ" -e --slurpfile cat "$_work/catalog-entry.json" '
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
        (.sha256 | type == "string" and length == 64 and test("^[0-9a-f]{64}$"))
    ' "$_work/content/manifest.json" >/dev/null || fail 'Embedded manifest.json does not match catalog entry.'

    # Verify settings_schema defaults are valid
    schema_defaults "$_work/content/manifest.json" > "$_work/defaults.json" || fail 'Invalid settings_schema in manifest.json.'

    # Compute and verify payload_sha256
    _expected_payload=$("$JQ" -r '.sha256' "$_work/content/manifest.json")
    _actual_payload=$(compute_payload_sha256 "$_work/content")
    [ "$_actual_payload" = "$_expected_payload" ] || fail 'Payload SHA-256 mismatch.'

    "$JQ" --arg sid "$sid" --slurpfile cfg "$SOURCES_FILE" '
        ($cfg[0].sources[] | select(.id==$sid)) as $s |
        . + {source_id:$sid,source_name:$s.name,source_url:$s.url,official:$s.official}
    ' "$_work/catalog-entry.json" > "$_work/content/metadata.json" || fail 'Cannot save metadata.'
    STAGED_DIR=$_work/content
    touch "$STAGED_DIR/DISABLED" "$STAGED_DIR/INSTALLING" &&
        chmod 755 "$STAGED_DIR" && chmod -R a+rX "$STAGED_DIR/payload" || fail 'Cannot prepare staged package.'
}

create_backup() {
    _tag=${1:-manual}
    _ts=$(date +%Y%m%d%H%M%S) || fail 'Cannot timestamp backup.'
    _bdir=$ROOT/backups/${_tag}-${_ts}-$$
    _stage=$ROOT/backups/.backup-$$
    mkdir "$_stage" || fail 'Cannot create backup directory.'
    trap 'rm -rf "$_stage"' EXIT
    cp -R "$ROOT/config" "$_stage/config" || fail 'Backup of config failed.'
    for _p in "$ROOT"/packages/*; do
        [ -d "$_p" ] || continue
        printf '%s\n' "${_p##*/}" || fail 'Cannot write package list.'
    done > "$_stage/installed.txt" || fail 'Cannot create package list.'
    date '+%Y-%m-%d %H:%M:%S' > "$_stage/timestamp" || fail 'Cannot timestamp backup.'
    mv "$_stage" "$_bdir" && cp "$_bdir/timestamp" "$ROOT/state/last-backup" || fail 'Cannot publish backup.'
    # Sort manager-created backups by timestamp, excluding recovery copies.
    for _dir in "$ROOT"/backups/*; do
        [ -f "$_dir/installed.txt" ] || continue
        _name=${_dir##*/}
        _prefix=${_name%-*}
        printf '%s %s\n' "${_prefix##*-}" "$_name"
    done | sort -r | sed '1,20d' | while read -r _stamp _name; do
        rm -rf "$ROOT/backups/$_name" || exit 1
    done || fail 'Cannot prune backups.'
    printf '%s' "$_bdir"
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
    _online=false; [ ! -f "$RUN/online" ] || _online=$(cat "$RUN/online")
    case $_online in true|false) ;; *) _online=false;; esac

    _has_backup=false
    for _dir in "$ROOT"/backups/*; do
        [ ! -d "$_dir" ] || { _has_backup=true; break; }
    done
    _r_avail=false; { [ -x "$ROOT/system/nactopus-rescue.sh" ] || [ -f "$ROOT/state/boot-count" ] || [ -f "$ROOT/state/rescue-available" ]; } && _r_avail=true
    _r_boot=0
    if [ -r "$ROOT/state/boot-count" ]; then
        IFS= read -r _bc < "$ROOT/state/boot-count" || :
        case $_bc in ''|*[!0-9]*) _r_boot=0;; *) _r_boot=$_bc;; esac
    fi
    _r_ov=false; [ -e "$ROOT/state/overlay-disabled" ] && _r_ov=true
    _r_tw=false; [ -e "$ROOT/state/tweaks-disabled" ] && _r_tw=true
    _r_bk='Never'
    if [ -r "$ROOT/state/last-backup" ]; then
        IFS= read -r _lb < "$ROOT/state/last-backup" || :
        [ -n "$_lb" ] && _r_bk=$_lb
    fi
    _r_part=true; [ -e "$ROOT/state/partition-error" ] && _r_part=false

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
            --argjson sv "$_sv" \
            --arg icon_ov "$_icon_ov" \
            --argjson origin "$_origin" '. + $origin + {installed:true, quarantined:$q, enabled:$enabled, reboot_needed:$reboot, update_available:$upd, settings_values:$sv} + (if $icon_ov != "" then {icon:$icon_ov} else {} end)' \
            "$_mf" >> "$_inst_file" 2>/dev/null || return 1
    done

    "$JQ" -n \
        --argjson online "$_online" \
        --arg ver "$NACTOPUS_VERSION" \
        --arg repo "$INDEX_URL" \
        --arg wave "$_w" \
        --arg fw "$_fw" \
        --argjson hw "$_hw" \
        --argjson heartbeat "$(date +%s)" \
        --argjson backup "$_has_backup" \
        --argjson r_avail "$_r_avail" \
        --argjson r_boot "$_r_boot" \
        --argjson r_ov "$_r_ov" \
        --argjson r_tw "$_r_tw" \
        --arg r_bk "$_r_bk" \
        --argjson r_part "$_r_part" \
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
        {
            online: $online,
            daemon_alive: true, heartbeat_ts:$heartbeat,
            nactopus_version: $ver,
            repo_url: $repo,
            device: { wave: $wave, firmware: $fw, hardware: $hw },
            rescue: {
                available: $r_avail, backup_available:$backup,
                boot_count: $r_boot,
                overlay_disabled: $r_ov,
                tweaks_disabled: $r_tw,
                last_backup: $r_bk,
                partition_ok: $r_part
            },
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
    [ "$valid_count" -gt 0 ] || fail 'Offline and no valid cached index is available.'
    [ "$online" = true ] || [ "$rejected" = false ] || fail 'Catalog verification failed. Previous cache retained.'
    cat "$ROOT/cache/index.json" ;;

status)
    [ $# = 1 ] || fail 'Usage: status'
    status ;;

snapshot)
    [ $# = 1 ] || fail 'Usage: snapshot'
    snapshot ;;

backup)
    [ $# = 1 ] || fail 'Usage: backup'
    bdir=$(create_backup manual) || exit 1
    "$JQ" -n --arg backup "$bdir" '{ok:true,backup:$backup}' ;;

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
    work=$ROOT/cache/install-$$; mkdir "$work" || fail 'Cannot create staging directory.'
    trap 'rm -rf "$work"' EXIT
    trap 'exit 1' HUP INT TERM
    stage_and_verify "$id" "$index" "$work"
    backup=$(create_backup "$id") || exit 1
    mv "$STAGED_DIR" "$ROOT/packages/$id" || fail 'Cannot install package.'
    cfg=$ROOT/config/$id.json
    if [ ! -f "$cfg" ]; then
        mv -f "$work/defaults.json" "$cfg" || fail 'Cannot initialize package config.'
    fi
    if ! run_hook "$ROOT/packages/$id" "$id" install.sh; then
        rm -rf "$ROOT/packages/$id"
        fail 'Package install.sh hook failed.'
    fi
    rm -f "$ROOT/packages/$id/INSTALLING" || fail 'Cannot finish install.'
    "$JQ" -n --arg id "$id" --arg backup "$backup" '{ok:true,id:$id,backup:$backup}' ;;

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
    work=$ROOT/cache/update-$$; mkdir "$work" || fail 'Cannot create staging directory.'
    trap 'rm -rf "$work"' EXIT
    trap 'exit 1' HUP INT TERM
    stage_and_verify "$id" "$index" "$work"
    cfg=$ROOT/config/$id.json
    prev=$ROOT/backups/update-prev-$id-$$
    was_enabled=false; [ ! -e "$p/DISABLED" ] && was_enabled=true
    old_settings='{}'
    if [ -f "$cfg" ]; then
        old_settings=$(cat "$cfg") || fail 'Cannot read old settings.'
    fi
    validate_and_merge_config "$STAGED_DIR/manifest.json" "$work/defaults.json" "$old_settings" true > "$work/migrated" ||
        fail 'Cannot migrate settings.'
    backup=$(create_backup "update-$id") || exit 1
    mkdir "$prev" || fail 'Cannot prepare recovery directory.'
    [ ! -f "$cfg" ] || cp "$cfg" "$prev/config.json" || fail 'Cannot preserve old settings.'
    if [ "$was_enabled" = true ]; then
        run_hook "$p" "$id" disable.sh || fail 'Cannot disable existing package before update.'
    fi
    mv "$p" "$prev/package" || fail 'Cannot preserve old package.'
    rollback_update() {
        _failed=false
        if [ -d "$p" ]; then
            [ -e "$p/INSTALLING" ] || run_hook "$p" "$id" disable.sh || _failed=true
            mv "$p" "$work/failed" || _failed=true
        fi
        if [ -f "$prev/config.json" ]; then
            cp "$prev/config.json" "$work/config" && mv -f "$work/config" "$cfg" || _failed=true
        else
            rm -f "$cfg" || _failed=true
        fi
        [ ! -e "$p" ] && cp -Rp "$prev/package" "$work/restore" &&
            touch "$work/restore/DISABLED" && mv "$work/restore" "$p" || _failed=true
        if [ "$_failed" = false ] && [ "$was_enabled" = true ] && [ ! -e "$ROOT/state/tweaks-disabled" ]; then
            run_hook "$p" "$id" enable.sh && run_hook "$p" "$id" apply.sh && rm -f "$p/DISABLED" || _failed=true
        fi
        if [ "$_failed" = true ]; then
            [ -d "$p" ] || mkdir "$p"
            quarantine "$p" update-rollback-failed
            fail "Update rollback failed. Recovery files in $prev."
        fi
        fail "Update failed. Previous version restored. Recovery files in $prev."
    }
    mv "$STAGED_DIR" "$p" && mv -f "$work/migrated" "$cfg" &&
        run_hook "$p" "$id" install.sh && rm -f "$p/INSTALLING" || rollback_update
    if [ "$was_enabled" = true ] && [ ! -e "$ROOT/state/tweaks-disabled" ]; then
        run_hook "$p" "$id" enable.sh && run_hook "$p" "$id" apply.sh && rm -f "$p/DISABLED" || rollback_update
    fi
    mark_reboot || rollback_update
    rm -rf "$prev" || fail 'Cannot clean recovery directory.'
    "$JQ" -n --arg id "$id" --arg version "$new_ver" --arg backup "$backup" '{ok:true,id:$id,version:$version,backup:$backup}' ;;

uninstall|enable|disable|apply|get-config|set-config|set-config-json)
    command=$1; [ $# -ge 2 ] && valid_id "$2" || fail 'Invalid package ID.'
    id=$2; p=$ROOT/packages/$id; [ -d "$p" ] || fail 'Package is not installed.'
    case $command in enable|apply) check_package;; esac
    case $command in
        uninstall)
            [ $# = 2 ] || fail 'Usage: uninstall <id>'
            if [ ! -e "$p/DISABLED" ]; then
                run_hook "$p" "$id" disable.sh || fail 'Disable failed; aborting uninstall.'
                : > "$p/DISABLED"
            fi
            run_hook "$p" "$id" uninstall.sh || fail 'Package uninstall.sh failed.'
            rm -rf "$p" || fail 'Uninstall failed.' ;;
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
            cp "$cfg" "$cfg.prev" || fail 'Cannot back up previous config.'
            printf '%s\n' "$new_cfg" > "$cfg.$$" && mv -f "$cfg.$$" "$cfg" || { rm -f "$cfg.$$" "$cfg.prev"; fail 'Cannot save config.'; }
            if [ ! -e "$p/QUARANTINED" ] && [ ! -e "$p/INSTALLING" ] && [ ! -e "$p/DISABLED" ] && [ ! -e "$ROOT/state/tweaks-disabled" ]; then
                if ! run_hook "$p" "$id" apply.sh; then
                    if ! mv -f "$cfg.prev" "$cfg" || ! run_hook "$p" "$id" apply.sh; then
                        quarantine "$p" config-rollback-failed
                        fail 'Config rollback failed. Package quarantined.'
                    fi
                    fail 'Package apply.sh failed; restored previous settings.'
                fi
                mark_reboot || fail 'Cannot record reboot.'
            fi
            rm -f "$cfg.prev" ;;
    esac
    "$JQ" -n --arg id "$id" --arg command "$command" '{ok:true,id:$id,command:$command}' ;;

*) fail 'Unknown command.';;
esac
