#!/bin/sh
# Nactopus source discovery, onboarding, verification and cache helper.
#
# This file is both a library sourced by daemon/nactopus-pkg.sh immediately
# before its CLI dispatch and a standalone CLI for source operations.
# POSIX sh / BusyBox 1.21.1 and jq >= 1.5 compatible. No bashisms.
umask 077
LC_ALL=C
export LC_ALL

ROOT=${ROOT:-${NACTOPUS_ROOT:-/opt/nactopus}}
RUN=${RUN:-${NACTOPUS_RUN:-/tmp/nactopus}}
SOURCES_FILE=${SOURCES_FILE:-$ROOT/etc/sources.json}
SOURCES_CACHE=${SOURCES_CACHE:-$RUN/cache/sources}
SOURCES_STATUS=${SOURCES_STATUS:-$RUN/sources-status.json}
MERGED_CACHE=${MERGED_CACHE:-$RUN/cache/index.json}
SOURCES_TOKEN_DIR=${SOURCES_TOKEN_DIR:-${NACTOPUS_SOURCE_TOKEN_DIR:-$RUN/source-tokens}}
SOURCES_MUTATION_LOCK=${SOURCES_MUTATION_LOCK:-${NACTOPUS_SOURCE_LOCK:-$RUN/source-mutation.lock}}
SOURCES_OFFICIAL_DEMO_URL='https://raw.githubusercontent.com/rootedetc/nactopus-demo-source/main/index.json'
SOURCES_NACTOPUS_URL='https://github.com/rootedetc/Nactopus/releases/latest/download/nactopus-release.json'
SOURCES_DEFAULT_INDEX=${NACTOPUS_INDEX_URL:-$SOURCES_OFFICIAL_DEMO_URL}
INDEX_URL=${INDEX_URL:-$SOURCES_DEFAULT_INDEX}
SOURCES_TMP_SEQ=${SOURCES_TMP_SEQ:-0}

sources_find_cmd() {
    case "$1" in
        */*)
            [ -f "$1" ] && [ -x "$1" ] || return 1
            printf '%s\n' "$1"
            return 0
            ;;
    esac
    _sfc_old_ifs=${IFS-}
    _sfc_ifs_set=${IFS+x}
    _sfc_noglob=0
    case $- in *f*) _sfc_noglob=1 ;; esac
    _sfc_path=${PATH-}
    if [ -z "$_sfc_path" ]; then
        _sfc_path=.
    else
        case $_sfc_path in *:) _sfc_path="${_sfc_path}." ;; esac
    fi
    IFS=:
    set -f
    for _sfc_dir in $_sfc_path; do
        [ -n "$_sfc_dir" ] || _sfc_dir=.
        if [ -f "$_sfc_dir/$1" ] && [ -x "$_sfc_dir/$1" ]; then
            if [ "$_sfc_ifs_set" = x ]; then IFS=$_sfc_old_ifs; else unset IFS; fi
            if [ "$_sfc_noglob" -eq 0 ]; then set +f; fi
            printf '%s\n' "$_sfc_dir/$1"
            return 0
        fi
    done
    if [ "$_sfc_ifs_set" = x ]; then IFS=$_sfc_old_ifs; else unset IFS; fi
    if [ "$_sfc_noglob" -eq 0 ]; then set +f; fi
    return 1
}

sources_has_cmd() {
    sources_find_cmd "$1" >/dev/null 2>&1
}

if [ -z "${JQ:-}" ] || [ ! -x "${JQ:-/nonexistent}" ]; then
    if [ -x "$ROOT/bin/jq" ]; then
        JQ=$ROOT/bin/jq
    else
        JQ=$(sources_find_cmd jq 2>/dev/null || :)
    fi
fi

sources_load_conf() {
    _slc_conf=$ROOT/etc/nactopus.conf
    [ -r "$_slc_conf" ] || return 0
    _slc_cr=$(printf '\r')
    while IFS='=' read -r _slc_k _slc_v || [ -n "$_slc_k" ]; do
        _slc_k=${_slc_k%"$_slc_cr"}
        _slc_v=${_slc_v%"$_slc_cr"}
        case $_slc_k in ''|'#'*) continue ;; esac
        case $_slc_v in
            \"*\") _slc_v=${_slc_v#\"}; _slc_v=${_slc_v%\"} ;;
            \'*\') _slc_v=${_slc_v#\'}; _slc_v=${_slc_v%\'} ;;
        esac
        case $_slc_k in
            NACTOPUS_INDEX_URL) [ -z "${NACTOPUS_INDEX_URL+x}" ] && NACTOPUS_INDEX_URL=$_slc_v ;;
            NACTOPUS_SOURCE_TIMEOUT) [ -z "${NACTOPUS_SOURCE_TIMEOUT+x}" ] && NACTOPUS_SOURCE_TIMEOUT=$_slc_v ;;
            NACTOPUS_SOURCE_MAX_BYTES) [ -z "${NACTOPUS_SOURCE_MAX_BYTES+x}" ] && NACTOPUS_SOURCE_MAX_BYTES=$_slc_v ;;
            NACTOPUS_MAX_DOWNLOAD_BYTES) [ -z "${NACTOPUS_MAX_DOWNLOAD_BYTES+x}" ] && NACTOPUS_MAX_DOWNLOAD_BYTES=$_slc_v ;;
        esac
    done < "$_slc_conf"
}

sources_hard_fail() {
    printf '%s\n' "$*" >&2
    exit 1
}

sources_tmp_path() {
    SOURCES_TMP_SEQ=$((SOURCES_TMP_SEQ + 1))
    _stp_name=$1
    printf '%s/%s.%s.%s' "$RUN" "$_stp_name" "$$" "$SOURCES_TMP_SEQ"
}

sources_sha256_file() {
    _ssh_file=$1
    [ -f "$_ssh_file" ] || return 1
    if sources_has_cmd sha256sum; then
        _ssh_out=$(sha256sum "$_ssh_file" 2>/dev/null) || return 1
        _ssh_out=${_ssh_out%% *}
    elif sources_has_cmd shasum; then
        _ssh_out=$(shasum -a 256 "$_ssh_file" 2>/dev/null) || return 1
        _ssh_out=${_ssh_out%% *}
    elif sources_has_cmd openssl; then
        _ssh_out=$(openssl dgst -sha256 "$_ssh_file" 2>/dev/null) || return 1
        _ssh_out=${_ssh_out##* }
    else
        return 1
    fi
    _ssh_out=$(printf '%s' "$_ssh_out" | tr 'A-F' 'a-f')
    case $_ssh_out in
        [0-9a-f][0-9a-f]*) ;;
        *) return 1 ;;
    esac
    [ "${#_ssh_out}" -eq 64 ] || return 1
    printf '%s' "$_ssh_out"
}

sources_sha256_str() {
    _sss_tmp=$(sources_tmp_path strsha)
    printf '%s' "$1" > "$_sss_tmp" || return 1
    _sss_out=$(sources_sha256_file "$_sss_tmp") || { rm -f "$_sss_tmp"; return 1; }
    rm -f "$_sss_tmp"
    printf '%s' "$_sss_out"
}

sources_utc_now() {
    date -u +%Y-%m-%dT%H:%M:%SZ
}

sources_now_epoch() {
    date +%s
}

sources_boot_id() {
    _sbi_rescue=''
    [ "$ROOT" != /opt/nactopus ] || _sbi_rescue=/run/nactopus/boot-id
    for _sbi_file in "${NACTOPUS_BOOT_ID_FILE:-}" "$_sbi_rescue" "$ROOT/run/nactopus/boot-id" "$RUN/boot-id" /proc/sys/kernel/random/boot_id; do
        [ -n "$_sbi_file" ] || continue
        [ -r "$_sbi_file" ] || continue
        _sbi_val=$(tr -d '[:space:]' < "$_sbi_file" 2>/dev/null || :)
        [ -n "$_sbi_val" ] || continue
        printf '%s' "$_sbi_val"
        return 0
    done
    _sbi_val=$(printf '%s' "${NACTOPUS_BOOT_ID:-}" | tr -d '[:space:]')
    printf '%s' "${_sbi_val:-unknown}"
}

sources_ensure_runtime() {
    for _ser_path in "$RUN" "$RUN/cache" "$SOURCES_CACHE" "$SOURCES_TOKEN_DIR" "$ROOT/etc"; do
        [ ! -L "$_ser_path" ] || sources_hard_fail 'Unsafe source runtime symlink.'
    done
    mkdir -p "$ROOT/etc" "$RUN" "$RUN/cache" "$SOURCES_CACHE" "$SOURCES_TOKEN_DIR" 2>/dev/null || return 1
    chmod 755 "$RUN" 2>/dev/null || :
    chmod 700 "$RUN/cache" "$SOURCES_CACHE" "$SOURCES_TOKEN_DIR" 2>/dev/null || :
    return 0
}

sources_require_jq() {
    [ -n "${JQ:-}" ] && [ -x "$JQ" ] || return 1
}

# ---------------------------------------------------------------------------
# URL normalization
# ---------------------------------------------------------------------------

# Old normalizer retained only for migrating existing stored shorthand records.
normalize_source_url_legacy() {
    sources_require_jq || return 1
    "$JQ" -ner --arg u "$1" '
        $u | gsub("\\A[ \\r]+|[ \\r]+\\z";"") |
        select(test("\\Ahttps://[^/?#]") and (test("[[:space:][:cntrl:]]")|not)) |
        if test("\\Ahttps://github\\.com/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+/?\\z")
        then "https://raw.githubusercontent.com/" + (split("/")[3:5]|join("/")) + "/main/index.json"
        else . end' 2>/dev/null
}

# New input normalizer:
#  - owner/repo and bare HTTPS GitHub repository URLs (/ or .git optional)
#    -> https://github.com/OWNER/REPO/releases/latest/download/nactopus.json
#  - explicit HTTPS JSON URLs and raw index feeds are preserved.
# Rejects credentials, query, fragments, encoded separators/traversal and
# traversal path segments. Prints canonical URL on stdout; sets
# _SOURCES_NORM_ERROR for callers that report it.
normalize_source_url() {
    sources_require_jq || return 1
    _nsu_raw=$1
    # Trim leading/trailing whitespace; internal whitespace/control is rejected.
    _nsu_in=$(printf '%s' "$_nsu_raw" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
    if [ -z "$_nsu_in" ]; then
        _SOURCES_NORM_ERROR='URL is empty.'
        return 1
    fi
    if printf '%s' "$_nsu_in" | LC_ALL=C grep -q '[[:space:][:cntrl:]]' 2>/dev/null; then
        _SOURCES_NORM_ERROR='URL contains whitespace or control characters.'
        return 1
    fi
    case $_nsu_in in
        http://*|HTTP://*|Http://*)
            _SOURCES_NORM_ERROR='Only HTTPS source URLs are accepted.'
            return 1 ;;
    esac
    # owner/repo shorthand (no scheme, exactly one slash; optional trailing
    # slash and .git suffix).
    case $_nsu_in in
        *://*)
            ;;
        */*)
            _nsu_short=$_nsu_in
            case $_nsu_short in
                */) _nsu_short=${_nsu_short%/} ;;
            esac
            _nsu_seg1=${_nsu_short%%/*}
            _nsu_rest=${_nsu_short#*/}
            case $_nsu_rest in
                */*) _SOURCES_NORM_ERROR='Expected owner/repo.'; return 1 ;;
            esac
            _nsu_seg2=$_nsu_rest
            case $_nsu_seg2 in
                *.git) _nsu_seg2=${_nsu_seg2%.git} ;;
            esac
            if ! sources_validate_github_segments "$_nsu_seg1" "$_nsu_seg2"; then
                return 1
            fi
            printf 'https://github.com/%s/%s/releases/latest/download/nactopus.json' "$_nsu_seg1" "$_nsu_seg2"
            return 0 ;;
        *)
            _SOURCES_NORM_ERROR='Expected owner/repo or an HTTPS URL.'
            return 1 ;;
    esac
    # Explicit HTTPS URL. Reject credentials, query, fragment, backslash,
    # encoded separators/traversal and unsafe path segments.
    case $_nsu_in in
        https://*) ;;
        *)
            _SOURCES_NORM_ERROR='Only HTTPS source URLs are accepted.'
            return 1 ;;
    esac
    case $_nsu_in in
        *'#'*)
            _SOURCES_NORM_ERROR='URL fragments are not allowed.'
            return 1 ;;
        *'?'*)
            _SOURCES_NORM_ERROR='URL query strings are not allowed.'
            return 1 ;;
        *\\*)
            _SOURCES_NORM_ERROR='Backslashes are not allowed in URLs.'
            return 1 ;;
        *%*)
            _nsu_low=$(printf '%s' "$_nsu_in" | tr 'A-F' 'a-f')
            case $_nsu_low in
                *%2f*|*%5c*|*%2e*)
                    _SOURCES_NORM_ERROR='Encoded separators or traversal are not allowed.'
                    return 1 ;;
            esac ;;
    esac
    _nsu_rest=${_nsu_in#https://}
    _nsu_auth=${_nsu_rest%%/*}
    _nsu_path=''
    case $_nsu_rest in
        */*) _nsu_path=/${_nsu_rest#*/} ;;
    esac
    case $_nsu_auth in
        ''|*@*|*' '*)
            _SOURCES_NORM_ERROR='URL credentials or empty host are not allowed.'
            return 1 ;;
    esac
    case $_nsu_auth in
        *:*)
            _nsu_host=${_nsu_auth%%:*}
            _nsu_port=${_nsu_auth#*:}
            case $_nsu_port in
                ''|*[!0-9]*) _SOURCES_NORM_ERROR='Invalid URL port.'; return 1 ;;
            esac
            _nsu_host=$(printf '%s' "$_nsu_host" | tr 'A-Z' 'a-z')
            if [ "$_nsu_host" = github.com ]; then
                _SOURCES_NORM_ERROR='GitHub URLs must not include a port.'
                return 1
            fi ;;
        *)
            _nsu_host=$(printf '%s' "$_nsu_auth" | tr 'A-Z' 'a-z') ;;
    esac
    case $_nsu_host in
        ''|.*|*..*|*[!a-z0-9.-]*)
            _SOURCES_NORM_ERROR='Invalid URL host.'
            return 1 ;;
    esac
    # Reject traversal and encoded traversal in path.
    case $_nsu_path in
        *//*)
            _SOURCES_NORM_ERROR='Empty path segments are not allowed.'
            return 1 ;;
        */../*|*/..|../*|..)
            _SOURCES_NORM_ERROR='Path traversal is not allowed.'
            return 1 ;;
        */./*|*/.|./*|.)
            _SOURCES_NORM_ERROR='Path traversal is not allowed.'
            return 1 ;;
    esac
    _nsu_lowpath=$(printf '%s' "$_nsu_path" | tr 'A-F' 'a-f')
    case $_nsu_lowpath in
        *%2f*|*%5c*|*%2e*|*%00*)
            _SOURCES_NORM_ERROR='Encoded separators or traversal are not allowed.'
            return 1 ;;
    esac
    if [ "$_nsu_host" = github.com ]; then
        # GitHub repository URL: exactly two safe segments after optional
        # trailing slash and optional .git suffix. Also allow an explicit
        # release-asset catalog JSON URL (releases/download/.../*.json).
        _nsu_gpath=${_nsu_path#/}
        _nsu_sep1=${_nsu_gpath%%/*}
        _nsu_tail=${_nsu_gpath#*/}
        _nsu_sep2=${_nsu_tail%%/*}
        if ! sources_validate_github_segments "$_nsu_sep1" "$_nsu_sep2"; then
            return 1
        fi
        if [ "$_nsu_tail" = "$_nsu_sep2" ]; then
            _nsu_repo=$_nsu_sep2
            case $_nsu_repo in
                *.git) _nsu_repo=${_nsu_repo%.git} ;;
            esac
            if ! sources_validate_github_segments "$_nsu_sep1" "$_nsu_repo"; then
                return 1
            fi
            printf 'https://github.com/%s/%s/releases/latest/download/nactopus.json' "$_nsu_sep1" "$_nsu_repo"
            return 0
        fi
        if [ "$_nsu_tail" = "$_nsu_sep2/" ]; then
            _nsu_repo=$_nsu_sep2
            case $_nsu_repo in
                *.git) _nsu_repo=${_nsu_repo%.git} ;;
            esac
            if ! sources_validate_github_segments "$_nsu_sep1" "$_nsu_repo"; then
                return 1
            fi
            printf 'https://github.com/%s/%s/releases/latest/download/nactopus.json' "$_nsu_sep1" "$_nsu_repo"
            return 0
        fi
        case $_nsu_tail in
            "$_nsu_sep2/releases/download/"[!/]*.json|"$_nsu_sep2/releases/latest/download/"[!/]*.json)
                _nsu_asset=${_nsu_tail##*/}
                case $_nsu_asset in
                    *'..'*|'') ;;
                    *.json)
                        printf 'https://github.com%s' "$_nsu_path"
                        return 0 ;;
                esac ;;
        esac
        _SOURCES_NORM_ERROR='GitHub repository URLs must have exactly two path segments.'
        return 1
    fi
    # Explicit HTTPS URL: preserve path (canonicalize host case only).
    if [ -n "$_nsu_port" ]; then
        printf 'https://%s:%s%s' "$_nsu_host" "$_nsu_port" "$_nsu_path"
    else
        printf 'https://%s%s' "$_nsu_host" "$_nsu_path"
    fi
}

sources_validate_github_segments() {
    _svg_a=$1
    _svg_b=$2
    [ -n "$_svg_a" ] && [ -n "$_svg_b" ] || { _SOURCES_NORM_ERROR='GitHub owner and repository are required.'; return 1; }
    case $_svg_a in
        .|..|*..*|*[!A-Za-z0-9._-]*) _SOURCES_NORM_ERROR='Invalid GitHub owner.'; return 1 ;;
    esac
    case $_svg_b in
        .|..|*..*|*[!A-Za-z0-9._-]*) _SOURCES_NORM_ERROR='Invalid GitHub repository.'; return 1 ;;
    esac
    [ "${#_svg_a}" -le 100 ] && [ "${#_svg_b}" -le 100 ] || { _SOURCES_NORM_ERROR='GitHub path segment too long.'; return 1; }
    return 0
}

# Normalize stored source URL: preserve already-stored explicit/raw/new URLs;
# if a legacy bare GitHub shorthand slipped in, migrate with old normalizer.
sources_normalize_stored_url() {
    _snsu=$1
    _snsu_trim=$(printf '%s' "$_snsu" | sed 's/^[ 	]*//; s/[ 	]*$//')
    case $_snsu_trim in
        https://github.com/*)
            _snsu_rest=${_snsu_trim#https://github.com/}
            _snsu_rest=${_snsu_rest%/}
            case $_snsu_rest in
                */*)
                    _snsu_after=${_snsu_rest#*/}
                    case $_snsu_after in
                        */*|'') ;;
                        *)
                            normalize_source_url_legacy "$_snsu_trim" && return 0
                            return 1 ;;
                    esac ;;
            esac ;;
    esac
    normalize_source_url "$_snsu_trim"
}

sources_identity() {
    _si_url=$1
    case $_si_url in
        https://github.com/*)
            _si_rest=${_si_url#https://github.com/}
            _si_owner=${_si_rest%%/*}
            _si_rest2=${_si_rest#*/}
            _si_repo=${_si_rest2%%/*}
            if [ -n "$_si_owner" ] && [ -n "$_si_repo" ]; then
                printf 'github:%s/%s' "$(printf '%s' "$_si_owner" | tr 'A-Z' 'a-z')" "$(printf '%s' "$_si_repo" | tr 'A-Z' 'a-z')"
                return 0
            fi ;;
        https://raw.githubusercontent.com/*)
            _si_rest=${_si_url#https://raw.githubusercontent.com/}
            _si_owner=${_si_rest%%/*}
            _si_rest2=${_si_rest#*/}
            _si_repo=${_si_rest2%%/*}
            if [ -n "$_si_owner" ] && [ -n "$_si_repo" ]; then
                printf 'github:%s/%s' "$(printf '%s' "$_si_owner" | tr 'A-Z' 'a-z')" "$(printf '%s' "$_si_repo" | tr 'A-Z' 'a-z')"
                return 0
            fi ;;
    esac
    printf '%s' "$_si_url"
}

sources_valid_id() {
    case $1 in
        [a-z]*) ;;
        *) return 1 ;;
    esac
    case $1 in
        *[!a-z0-9_]*) return 1 ;;
    esac
    [ "${#1}" -le 64 ]
}

sources_valid_fingerprint() {
    case $1 in
        *[!0-9a-f]*) return 1 ;;
    esac
    [ "${#1}" -eq 64 ]
}

# ---------------------------------------------------------------------------
# Keys and fingerprints
# ---------------------------------------------------------------------------

source_key_file() {
    _skf_id=$1
    if [ -f "$ROOT/etc/keys/$_skf_id.pub" ] && [ ! -L "$ROOT/etc/keys/$_skf_id.pub" ]; then
        printf '%s' "$ROOT/etc/keys/$_skf_id.pub"
    elif [ "$_skf_id" = official ] && [ -f "$ROOT/etc/publisher.pub" ] && [ ! -L "$ROOT/etc/publisher.pub" ]; then
        printf '%s' "$ROOT/etc/publisher.pub"
    fi
}

# SHA-256 of DER SubjectPublicKeyInfo, lowercase hex. Both openssl and hash
# tool exits are checked.
sources_pem_fingerprint() {
    _spf_pem=$1
    [ -f "$_spf_pem" ] && [ ! -L "$_spf_pem" ] && [ -r "$_spf_pem" ] || return 1
    sources_has_cmd openssl || return 1
    _spf_der=$(sources_tmp_path pemfp)
    rm -f "$_spf_der"
    if ! openssl pkey -pubin -in "$_spf_pem" -outform DER -out "$_spf_der" 2>/dev/null; then
        rm -f "$_spf_der"
        return 1
    fi
    if [ ! -s "$_spf_der" ]; then
        rm -f "$_spf_der"
        return 1
    fi
    _spf_fp=$(sources_sha256_file "$_spf_der") || { rm -f "$_spf_der"; return 1; }
    rm -f "$_spf_der"
    _spf_fp=$(printf '%s' "$_spf_fp" | tr 'A-F' 'a-f')
    sources_valid_fingerprint "$_spf_fp" || return 1
    printf '%s' "$_spf_fp"
}

sources_pin_state() {
    _sps_id=$1
    _sps_key=$(source_key_file "$_sps_id")
    if [ -n "$_sps_key" ] && [ -r "$_sps_key" ]; then
        _sps_hash=$(sources_sha256_file "$_sps_key" 2>/dev/null || :)
        if [ -n "$_sps_hash" ]; then
            printf 'pin:%s' "$_sps_hash"
            return 0
        fi
    fi
    printf 'none'
}

# ---------------------------------------------------------------------------
# Optional signing / unsigned trust policy
# ---------------------------------------------------------------------------

# Populate _SRP_* globals for a configured source record.
# Only the exact built-in official demo URL with the official identity is
# auto-approved for unsigned installation. Third-party unsigned sources need a
# local trusted_unsigned:true approval bound to their canonical URL. Records
# claiming official identity with any other URL are spoofed and never trusted.
sources_record_policy() {
    _srp_id=${1:-}
    _SRP_URL=''
    _SRP_KIND='catalog'
    _SRP_OFFICIAL=false
    _SRP_BUILTIN_OFFICIAL=false
    _SRP_BUILTIN_NACTOPUS=false
    _SRP_SPOOF_OFFICIAL=false
    _SRP_AUTHORIZED_UNSIGNED=false
    _SRP_PINNED_KEY=''
    _SRP_RECORD_TRUSTED=false
    _SRP_TRUSTED_URL=''
    _SRP_CANONICAL=false
    [ -n "$_srp_id" ] || return 0
    [ -r "$SOURCES_FILE" ] || return 0
    _srp_json=$("$JQ" -c --arg id "$_srp_id" '
        [(.sources // [])[]? | select(type == "object" and .id == $id)][0] // empty
    ' "$SOURCES_FILE" 2>/dev/null || :)
    [ -n "$_srp_json" ] || return 0
    _srp_vals=$(printf '%s' "$_srp_json" | "$JQ" -r '
        [(if .official == true then "true" else "false" end),
         (.url // ""),
         (if .trusted_unsigned == true then "true" else "false" end),
         (.trusted_unsigned_url // ""),
         (.kind // "catalog")] | @tsv' 2>/dev/null || :)
    if [ -n "$_srp_vals" ]; then
        IFS='	' read -r _SRP_OFFICIAL _SRP_URL _SRP_RECORD_TRUSTED _SRP_TRUSTED_URL _SRP_KIND <<EOF
$_srp_vals
EOF
    fi
    [ -n "$_SRP_OFFICIAL" ] || _SRP_OFFICIAL=false
    [ -n "$_SRP_RECORD_TRUSTED" ] || _SRP_RECORD_TRUSTED=false
    [ -n "$_SRP_KIND" ] || _SRP_KIND=catalog
    case $_SRP_URL in
        "$SOURCES_OFFICIAL_DEMO_URL") _srp_exact=true ;;
        *) _srp_exact=false ;;
    esac
    if [ "$_SRP_OFFICIAL" = true ] && [ "$_srp_id" = official ] && [ "$_srp_exact" = true ]; then
        _SRP_BUILTIN_OFFICIAL=true
    fi
    if [ "$_SRP_OFFICIAL" = true ] && [ "$_srp_id" = nactopus ] &&
        [ "$_SRP_URL" = "$SOURCES_NACTOPUS_URL" ] && [ "$_SRP_KIND" = self_update ]; then
        _SRP_BUILTIN_NACTOPUS=true
    fi
    if [ "$_SRP_OFFICIAL" = true ] || [ "$_srp_id" = official ] || [ "$_srp_id" = nactopus ]; then
        if [ "$_SRP_BUILTIN_OFFICIAL" != true ] && [ "$_SRP_BUILTIN_NACTOPUS" != true ]; then
            _SRP_SPOOF_OFFICIAL=true
        fi
    fi
    _SRP_PINNED_KEY=$(source_key_file "$_srp_id" 2>/dev/null || :)
    if [ -z "$_SRP_PINNED_KEY" ]; then
        if [ -e "$ROOT/etc/keys/$_srp_id.pub" ] || [ -L "$ROOT/etc/keys/$_srp_id.pub" ]; then
            _SRP_PINNED_KEY='present'
        elif [ "$_srp_id" = official ] &&
            { [ -e "$ROOT/etc/publisher.pub" ] || [ -L "$ROOT/etc/publisher.pub" ]; }; then
            _SRP_PINNED_KEY='present'
        fi
    fi
    if [ "$_SRP_BUILTIN_OFFICIAL" = true ]; then
        _SRP_AUTHORIZED_UNSIGNED=true
        return 0
    fi
    if [ "$_SRP_BUILTIN_NACTOPUS" = true ]; then
        return 0
    fi
    [ "$_SRP_SPOOF_OFFICIAL" = true ] && return 0
    if [ -n "$_SRP_URL" ]; then
        _srp_norm=$(normalize_source_url "$_SRP_URL" 2>/dev/null || :)
        if [ -n "$_srp_norm" ] && [ "$_srp_norm" = "$_SRP_URL" ]; then
            _SRP_CANONICAL=true
        fi
    fi
    [ "$_SRP_CANONICAL" = true ] || return 0
    if [ "$_SRP_RECORD_TRUSTED" = true ] &&
        { [ -z "$_SRP_TRUSTED_URL" ] || [ "$_SRP_TRUSTED_URL" = "$_SRP_URL" ]; }; then
        _SRP_AUTHORIZED_UNSIGNED=true
        return 0
    fi
    if "$JQ" -e --arg u "$_SRP_URL" '
        (.unsigned_approvals | type) == "object" and .unsigned_approvals[$u] == true
    ' "$SOURCES_FILE" >/dev/null 2>&1; then
        _SRP_AUTHORIZED_UNSIGNED=true
    fi
    return 0
}

# Populate _SPOL_TRUSTED_UNSIGNED and _SPOL_INSTALL_AUTH from cryptographic
# verification state and the source's local unsigned trust policy. Pinned keys
# and invalid/unverifiable signature states never fall back to unsigned trust.
sources_trust_policy() {
    _stp_id=${1:-} _stp_verified=${2:-false} _stp_code=${3:-}
    sources_record_policy "$_stp_id"
    _SPOL_TRUSTED_UNSIGNED=false
    _SPOL_INSTALL_AUTH=false
    if [ "$_stp_verified" = true ]; then
        _SPOL_INSTALL_AUTH=true
        return 0
    fi
    case $_stp_code in
        bad_signature|key_changed|unsigned) return 0 ;;
    esac
    if [ -z "$_SRP_PINNED_KEY" ] && [ "$_SRP_AUTHORIZED_UNSIGNED" = true ] &&
        [ "$_SRP_SPOOF_OFFICIAL" != true ]; then
        _SPOL_TRUSTED_UNSIGNED=true
        _SPOL_INSTALL_AUTH=true
    fi
    return 0
}

# ---------------------------------------------------------------------------
# Catalog validation
# ---------------------------------------------------------------------------

sources_index_ok() {
    _sio_file=$1
    sources_require_jq || return 1
    [ -f "$_sio_file" ] && [ ! -L "$_sio_file" ] && [ -r "$_sio_file" ] || return 1
    "$JQ" -se '
        def valid_id: type == "string" and test("\\A[a-z][a-z0-9_]{0,63}\\z");
        def valid_https: type == "string" and test("\\Ahttps://[^/?#]") and (test("[[:space:][:cntrl:]]") | not);
        def valid_version:
            type == "string" and
            test("\\A(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\z") and
            (split(".") | all((tonumber) <= 2147483647));
        def vert: split(".") | map(tonumber);
        def cmpv($a; $b):
            if $a[0] != $b[0] then (if $a[0] < $b[0] then -1 else 1 end)
            elif $a[1] != $b[1] then (if $a[1] < $b[1] then -1 else 1 end)
            elif $a[2] != $b[2] then (if $a[2] < $b[2] then -1 else 1 end)
            else 0 end;
        def lower_update($v; $inc):
            if .lo == null then .lo = $v | .lo_inc = $inc
            else (cmpv($v; .lo)) as $c |
                if $c > 0 then .lo = $v | .lo_inc = $inc
                elif $c == 0 then .lo_inc = (.lo_inc and $inc)
                else . end
            end;
        def upper_update($v; $inc):
            if .hi == null then .hi = $v | .hi_inc = $inc
            else (cmpv($v; .hi)) as $c |
                if $c < 0 then .hi = $v | .hi_inc = $inc
                elif $c == 0 then .hi_inc = (.hi_inc and $inc)
                else . end
            end;
        def valid_constraint:
            type == "string" and length > 0 and (test("[[:space:]]") | not) and
            (split(",") | length >= 1 and all(
                test("\\A(>=|<=|>|<|=)([0-9]+\\.[0-9]+\\.[0-9]+)\\z") and
                (capture("\\A(>=|<=|>|<|=)(?<v>[0-9]+\\.[0-9]+\\.[0-9]+)\\z").v | valid_version)
            )) and
            ( [split(",")[] |
                capture("\\A(>=|<=|>|<|=)(?<v>[0-9]+\\.[0-9]+\\.[0-9]+)\\z") |
                {op: .op, v: (.v | vert)}] as $terms |
              (reduce $terms[] as $t ({lo:null, lo_inc:false, hi:null, hi_inc:false};
                 if $t.op == ">=" then lower_update($t.v; true)
                 elif $t.op == ">" then lower_update($t.v; false)
                 elif $t.op == "<=" then upper_update($t.v; true)
                 elif $t.op == "<" then upper_update($t.v; false)
                 elif $t.op == "=" then lower_update($t.v; true) | upper_update($t.v; true)
                 else . end
              )) as $b |
              if ($b.lo != null and $b.hi != null) then
                  if cmpv($b.lo; $b.hi) < 0 then true
                  elif cmpv($b.lo; $b.hi) == 0 then ($b.lo_inc and $b.hi_inc)
                  else false end
              else true end );
        def valid_settings_schema:
            type == "array" and
            ([.[].key] | length == (unique | length)) and
            all(.[];
                . as $c |
                type == "object" and
                ($c.key | valid_id) and
                ($c.label | type == "string" and length > 0) and
                ($c.type as $t |
                    if $t == "toggle" then ($c.default | type == "boolean")
                    elif $t == "slider" then
                        ($c.min | type == "number" and floor == .) and
                        ($c.max | type == "number" and floor == .) and
                        ($c.step | type == "number" and floor == . and . > 0) and
                        ($c.min <= $c.max) and
                        ($c.default | type == "number" and floor == .) and
                        ($c.default >= $c.min) and ($c.default <= $c.max) and
                        ((($c.default - $c.min) % $c.step) == 0)
                    elif $t == "select" then
                        ($c.options | type == "array" and length > 0 and all(type == "string" and length > 0)) and
                        (($c.options | unique | length) == ($c.options | length)) and
                        ($c.default | type == "string") and
                        (($c.options | index($c.default)) != null)
                    else false end)
            );
        def valid_optional:
            . as $p |
            (if has("entrypoint") then
                ($p.entrypoint | type == "string" and
                 test("\\Apayload/[^\\\\]*\\.qml\\z") and
                 (test("//") | not) and
                 (test("(^|/)\\.\\.?(/|$)") | not) and
                 $p.category == "app")
             else true end) and
            (if has("summary") then ($p.summary | type == "string" and length > 0) else true end) and
            (if has("icon_url") then ($p.icon_url | valid_https) else true end) and
            (if has("screenshots") then
                ($p.screenshots | type == "array" and length <= 4 and all(valid_https))
             else true end) and
            (if has("changelog") then
                ($p.changelog | type == "string" and length > 0) or
                ($p.changelog | type == "array" and all(
                    (type == "string" and length > 0) or
                    (type == "object" and (.version | type == "string" and length > 0) and
                     (.notes | type == "string" and length > 0))))
             else true end) and
            (if has("min_manager") then ($p.min_manager | valid_version) else true end) and
            (if has("depends") then
                ($p.depends | type == "array") and
                (($p.depends | map(.id) | length) == ($p.depends | map(.id) | unique | length)) and
                all($p.depends[];
                    type == "object" and (keys == ["id","version"]) and
                    (.id | valid_id) and (.id != $p.id) and
                    (.version | valid_constraint))
             else true end) and
            (if has("lockstep") then
                ($p.lockstep | type == "array") and
                (($p.lockstep | unique | length) == ($p.lockstep | length)) and
                all($p.lockstep[];
                    . as $l |
                    type == "string" and ($l | valid_id) and ($l != $p.id) and
                    (($p.depends // []) | map(.id) | index($l) != null))
             else true end);
        length == 1 and (.[0] |
            type == "object" and
            .schema_version == 1 and
            ((has("repo") | not) or (.repo == null) or (.repo | type == "object")) and
            (.packages | type == "array") and
            all(.packages[];
                type == "object" and
                (.id | valid_id) and
                (.name | type == "string" and length > 0) and
                (.author | type == "string" and length > 0) and
                (.description | type == "string" and length > 0) and
                (.version | valid_version) and
                (.category as $c | ["app","interface","audio","camera","utility"] | index($c) != null) and
                (.icon | type == "string" and test("\\Apayload/[^\\\\]*\\.png\\z") and
                    (test("//") | not) and (test("(^|/)\\.\\.?(/|$)") | not)) and
                (.firmware | type == "array" and length > 0 and all(type == "string" and length > 0)) and
                (.hardware | type == "array" and all(type == "string" and length > 0)) and
                (.conflicts | type == "array" and all(valid_id)) and
                (.payload_sha256 | type == "string" and length == 64 and test("\\A[0-9a-f]{64}\\z")) and
                (.requires_reboot | type == "boolean") and
                (.settings_schema | valid_settings_schema) and
                ((has("example") | not) or (.example == null) or (.example | type == "boolean")) and
                ((.example == true) or (.url | valid_https)) and
                ((.example == true) or (.url == null) or (.url | valid_https)) and
                (.sha256 | type == "string" and length == 64 and test("\\A[0-9a-f]{64}\\z")) and
                valid_optional
            ) and
            ([.packages[].id] | length == (unique | length))
        )' "$_sio_file" >/dev/null 2>&1
}

index_ok() {
    sources_index_ok "$1"
}

# ---------------------------------------------------------------------------
# Sources file and status
# ---------------------------------------------------------------------------

save_sources() {
    _sav_tmp="$SOURCES_FILE.$$.tmp"
    if [ -L "$SOURCES_FILE" ]; then
        sources_hard_fail 'Unsafe sources file symlink.'
    fi
    if "$JQ" -e "$@" > "$_sav_tmp" 2>/dev/null; then
        if ! "$JQ" "$sources_jq_identity"'
            ([.sources[] | select(type == "object" and (.url | type) == "string") | (.url | src_identity)] |
             length == (unique | length))' "$_sav_tmp" >/dev/null 2>&1; then
            rm -f "$_sav_tmp"
            sources_hard_fail 'Duplicate source URL.'
        fi
        chmod 644 "$_sav_tmp" 2>/dev/null || :
        mv -f "$_sav_tmp" "$SOURCES_FILE" || { rm -f "$_sav_tmp"; sources_hard_fail 'Cannot save sources.'; }
    else
        rm -f "$_sav_tmp"
        sources_hard_fail 'Cannot save sources.'
    fi
}

sources_jq_identity='def src_identity:
  if test("\\Ahttps://github\\.com/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+(/.*)?\\z") then
    (split("/")[3:5] | join("/") | ascii_downcase) as $r | "github:" + $r
  elif test("\\Ahttps://raw\\.githubusercontent\\.com/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+(/.*)?\\z") then
    (split("/")[3:5] | join("/") | ascii_downcase) as $r | "github:" + $r
  else . end;'

ensure_sources_file() {
    sources_require_jq || sources_hard_fail 'jq is required.'
    sources_ensure_runtime || sources_hard_fail 'Cannot create source directories.'
    if [ ! -e "$SOURCES_FILE" ]; then
        _esf_tu=false
        [ "$INDEX_URL" = "$SOURCES_OFFICIAL_DEMO_URL" ] && _esf_tu=true
        save_sources -n --arg url "$INDEX_URL" --argjson tu "$_esf_tu" --arg nurl "$SOURCES_NACTOPUS_URL" \
            '{schema_version:1,sources:[
            ({id:"official",name:"Nactopus Demo Source",url:$url,official:true,enabled:true,removable:true} +
             (if $tu then {trusted_unsigned:true} else {} end)),
            {id:"nactopus",name:"Nactopus",url:$nurl,official:true,enabled:true,removable:false,kind:"self_update"}
            ]}'
    fi
    [ ! -L "$SOURCES_FILE" ] && [ -f "$SOURCES_FILE" ] || sources_hard_fail 'Invalid sources file.'
    # Migrate legacy git shorthand, seed the built-in Nactopus self-update
    # source for existing installations, and populate origin bindings before
    # validating/using the new rules. Existing IDs and URLs are preserved.
    _esf_tmp="$SOURCES_FILE.$$.mig"
    if "$JQ" --arg nact_url "$SOURCES_NACTOPUS_URL" "$sources_jq_identity"'
        def legacy_url:
            if test("\\Ahttps://github\\.com/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+/?\\z")
            then "https://raw.githubusercontent.com/" + (split("/")[3:5] | join("/")) + "/main/index.json"
            else . end;
        def builtin_nactopus:
            {id:"nactopus",name:"Nactopus",url:$nact_url,official:true,
             enabled:true,removable:false,kind:"self_update"};
        . as $doc |
        (if ($doc.bindings | type) == "object" then $doc.bindings else {} end) as $oldb |
        (if ($doc.sources | type) == "array" then ($doc.sources | map(
            if type == "object" and ((.url | type) == "string") then
                .url = (.url | legacy_url)
            else . end)) else $doc.sources end) as $mapped |
        .sources = (if ($mapped | type) == "array" then
            (if any($mapped[]; type == "object" and .id == "nactopus") then $mapped
             else $mapped + [builtin_nactopus] end)
        else $mapped end) |
        (if (.sources | type) == "array" then
            (.sources | map(. as $s |
                if ($s | type) == "object" and ($s.id | type) == "string" and ($s.url | type) == "string" and
                   (($oldb | has($s.id)) | not)
                then {key: $s.id, value: ($s.url | src_identity)}
                else empty end) | from_entries)
         else {} end) as $newb |
        ($oldb + $newb) as $finalb |
        .bindings = $finalb |
        if (.sources | type) == "array" and
           all(.sources[]; . as $s | type == "object" and ($s.id | type) == "string" and ($s.url | type) == "string" and
               (($finalb | has($s.id)) and ($finalb[$s.id] == ($s.url | src_identity))))
        then .
        else error("source origin binding mismatch") end
    ' "$SOURCES_FILE" > "$_esf_tmp" 2>/dev/null; then
    if ! "$JQ" -e '.schema_version == 1 and (.sources | type) == "array" and
            all(.sources[];
                type == "object" and
                (.id | type == "string" and test("\\A[a-z][a-z0-9_]{0,63}\\z")) and
                (.official | type == "boolean") and
                (.official == ((.id == "official") or (.id == "nactopus"))) and
                (.enabled | type == "boolean") and
                (.url | type == "string" and length > 0) and
                (.name | type == "string" and length > 0) and
                ((has("verified") | not) or (.verified | type == "boolean")) and
                ((has("featured") | not) or (.featured | type == "boolean")) and
                ((has("bundled") | not) or (.bundled | type == "boolean")) and
                ((has("trusted_unsigned") | not) or (.trusted_unsigned | type == "boolean")) and
                ((has("trusted_unsigned_url") | not) or
                    (.trusted_unsigned_url | type == "string")) and
                ((has("removable") | not) or (.removable | type == "boolean")) and
                ((has("kind") | not) or (.kind | type == "string")) and
                (if .id == "nactopus" then
                    (((.kind // "") == "") or (.kind == "self_update")) and
                    ((has("trusted_unsigned") | not) or (.trusted_unsigned == false))
                 else
                    (.kind // "catalog") == "catalog"
                 end)) and
            ([.sources[].id] | length == (unique | length)) and
            ((has("bindings") | not) or
                ((.bindings | type == "object") and
                 all(.bindings | to_entries[];
                    (.key | test("\\A[a-z][a-z0-9_]{0,63}\\z")) and
                    (.value | type == "string" and length > 0)))) and
            ((has("unsigned_approvals") | not) or
                ((.unsigned_approvals | type) == "object" and
                 all(.unsigned_approvals | to_entries[];
                    (.key | type == "string" and length > 0) and
                    (.value == true))))' "$_esf_tmp" >/dev/null 2>&1; then
            rm -f "$_esf_tmp"
            sources_hard_fail 'Invalid sources file.'
        fi
        _esf_old_hash=$(sources_sha256_file "$SOURCES_FILE" 2>/dev/null || :)
        _esf_new_hash=$(sources_sha256_file "$_esf_tmp" 2>/dev/null || :)
        if [ -z "$_esf_old_hash" ] || [ -z "$_esf_new_hash" ] || [ "$_esf_old_hash" != "$_esf_new_hash" ]; then
            chmod 644 "$_esf_tmp" 2>/dev/null || :
            mv -f "$_esf_tmp" "$SOURCES_FILE" || { rm -f "$_esf_tmp"; sources_hard_fail 'Cannot migrate sources file.'; }
        else
            rm -f "$_esf_tmp"
        fi
    else
        rm -f "$_esf_tmp"
        sources_hard_fail 'Invalid sources file.'
    fi
    if [ ! -e "$SOURCES_STATUS" ] || [ -L "$SOURCES_STATUS" ] ||
        ! "$JQ" -se 'length == 1 and (.[0] | type == "object")' "$SOURCES_STATUS" >/dev/null 2>&1; then
        rm -f "$SOURCES_STATUS"
        printf '{}\n' > "$SOURCES_STATUS.$$" && chmod 644 "$SOURCES_STATUS.$$" &&
            mv -f "$SOURCES_STATUS.$$" "$SOURCES_STATUS" || return 1
    fi
}

sources_status_ensure() {
    sources_ensure_runtime || return 1
    if [ ! -r "$SOURCES_STATUS" ] || [ -L "$SOURCES_STATUS" ] ||
        ! "$JQ" -se 'length == 1 and (.[0] | type == "object")' "$SOURCES_STATUS" >/dev/null 2>&1; then
        printf '{}\n' > "$SOURCES_STATUS.$$" && chmod 644 "$SOURCES_STATUS.$$" &&
            mv -f "$SOURCES_STATUS.$$" "$SOURCES_STATUS" || return 1
    fi
}

sources_status_remove() {
    sources_status_ensure || return 1
    _ssr_id=$1
    [ -n "$_ssr_id" ] || return 0
    "$JQ" --arg id "$_ssr_id" 'del(.[$id])' "$SOURCES_STATUS" > "$SOURCES_STATUS.$$" &&
        chmod 644 "$SOURCES_STATUS.$$" && mv -f "$SOURCES_STATUS.$$" "$SOURCES_STATUS"
}

sources_status_success() {
    _sss_id=$1 _sss_verified=$2 _sss_fp=$3 _sss_sha=$4
    sources_status_ensure || return 1
    _sss_now_iso=$(sources_utc_now)
    _sss_now_ts=$(sources_now_epoch)
    case $_sss_now_ts in ''|*[!0-9]*) _sss_now_ts=0 ;; esac
    "$JQ" --arg id "$_sss_id" --argjson verified "$_sss_verified" \
        --arg fp "$_sss_fp" --arg sha "$_sss_sha" \
        --arg iso "$_sss_now_iso" --argjson ts "$_sss_now_ts" '
        .[$id] = {
            status: "synced",
            error: "",
            error_code: null,
            http_status: null,
            retry_after: null,
            stale: false,
            verified: $verified,
            fingerprint: (if $fp == "" then null else $fp end),
            catalog_sha256: $sha,
            last_success: $iso,
            last_success_ts: $ts,
            last_attempt: $iso,
            last_attempt_ts: $ts,
            last_sync: $ts
        }' "$SOURCES_STATUS" > "$SOURCES_STATUS.$$" &&
        chmod 644 "$SOURCES_STATUS.$$" && mv -f "$SOURCES_STATUS.$$" "$SOURCES_STATUS"
}

sources_status_failure() {
    _ssf_id=$1 _ssf_msg=$2 _ssf_code=$3 _ssf_http=$4 _ssf_retry=$5 _ssf_stale=$6
    sources_status_ensure || return 1
    _ssf_now_iso=$(sources_utc_now)
    _ssf_now_ts=$(sources_now_epoch)
    case $_ssf_now_ts in ''|*[!0-9]*) _ssf_now_ts=0 ;; esac
    _ssf_http_json=null
    case $_ssf_http in ''|*[!0-9]*) ;; *) _ssf_http_json=$_ssf_http ;; esac
    _ssf_retry_json=null
    case $_ssf_retry in ''|*[!0-9]*) ;; *) _ssf_retry_json=$_ssf_retry ;; esac
    _ssf_status=error
    _ssf_stale_json=false
    if [ "$_ssf_stale" = true ]; then
        _ssf_status=stale
        _ssf_stale_json=true
    fi
    "$JQ" --arg id "$_ssf_id" --arg msg "$_ssf_msg" --arg code "$_ssf_code" \
        --argjson http "$_ssf_http_json" --argjson retry "$_ssf_retry_json" \
        --arg status "$_ssf_status" --argjson stale "$_ssf_stale_json" \
        --arg iso "$_ssf_now_iso" --argjson ts "$_ssf_now_ts" '
        (.[ $id ] // {}) as $old |
        .[$id] = {
            status: $status,
            error: $msg,
            error_code: (if $code == "" then null else $code end),
            http_status: $http,
            retry_after: $retry,
            stale: $stale,
            verified: ($old.verified // false),
            fingerprint: ($old.fingerprint // null),
            catalog_sha256: ($old.catalog_sha256 // null),
            last_success: ($old.last_success // null),
            last_success_ts: ($old.last_success_ts // null),
            last_attempt: $iso,
            last_attempt_ts: $ts,
            last_sync: ($old.last_sync // 0)
        }' "$SOURCES_STATUS" > "$SOURCES_STATUS.$$" &&
        chmod 644 "$SOURCES_STATUS.$$" && mv -f "$SOURCES_STATUS.$$" "$SOURCES_STATUS"
}

# Legacy-compatible status update used by older nactopus-pkg.sh branches.
record_status() {
    _rs_id=$1 _rs_status=$2 _rs_msg=$3
    if [ "$_rs_status" = remove ]; then
        sources_status_remove "$_rs_id"
        return $?
    fi
    sources_status_ensure || return 1
    _rs_now_iso=$(sources_utc_now)
    _rs_now_ts=$(sources_now_epoch)
    case $_rs_now_ts in ''|*[!0-9]*) _rs_now_ts=0 ;; esac
    _rs_status_ok=synced; _rs_stale=false
    if [ "$_rs_status" != synced ]; then _rs_status_ok=error; fi
    "$JQ" --arg id "$_rs_id" --arg status "$_rs_status" --arg msg "$_rs_msg" \
        --arg iso "$_rs_now_iso" --argjson ts "$_rs_now_ts" '
        (.[ $id ] // {}) as $old |
        .[$id] = ($old + {
            status: $status, error: $msg,
            last_attempt: $iso, last_attempt_ts: $ts,
            last_sync: (if $status == "synced" then $ts else ($old.last_sync // 0) end)
        } + (if $status == "synced" then
            {last_success: $iso, last_success_ts: $ts, stale:false, error_code:null, http_status:null, retry_after:null}
            else {stale:((.[ $id ].last_success // null) != null)} end))
    ' "$SOURCES_STATUS" > "$SOURCES_STATUS.$$" &&
        chmod 644 "$SOURCES_STATUS.$$" && mv -f "$SOURCES_STATUS.$$" "$SOURCES_STATUS"
}

# ---------------------------------------------------------------------------
# Locking and tokens
# ---------------------------------------------------------------------------

sources_lock_acquire() {
    [ "${SOURCES_LOCK_HELD:-0}" = 1 ] && return 0
    sources_ensure_runtime || return 1
    _sla_waits=0
    while ! mkdir "$SOURCES_MUTATION_LOCK" 2>/dev/null; do
        if [ -f "$SOURCES_MUTATION_LOCK/pid" ]; then
            _sla_pid=$(cat "$SOURCES_MUTATION_LOCK/pid" 2>/dev/null || :)
            case $_sla_pid in
                ''|*[!0-9]*) ;;
                *)
                    if ! kill -0 "$_sla_pid" 2>/dev/null; then
                        rm -rf "$SOURCES_MUTATION_LOCK"
                        continue
                    fi ;;
            esac
        fi
        _sla_waits=$((_sla_waits + 1))
        [ "$_sla_waits" -lt 100 ] || return 1
        sleep 0.1 2>/dev/null || sleep 1
    done
    printf '%s\n' "$$" > "$SOURCES_MUTATION_LOCK/pid" 2>/dev/null || {
        rmdir "$SOURCES_MUTATION_LOCK" 2>/dev/null || :
        return 1
    }
    SOURCES_LOCK_HELD=1
    return 0
}

sources_lock_release() {
    [ "${SOURCES_LOCK_HELD:-0}" = 1 ] || return 0
    if [ "$(cat "$SOURCES_MUTATION_LOCK/pid" 2>/dev/null || :)" = "$$" ]; then
        rm -rf "$SOURCES_MUTATION_LOCK"
    fi
    SOURCES_LOCK_HELD=0
    return 0
}

sources_random_token() {
    if sources_has_cmd openssl; then
        _srt_tok=$(openssl rand -hex 32 2>/dev/null || :)
        _srt_tok=$(printf '%s' "$_srt_tok" | tr 'A-F' 'a-f')
        if sources_valid_fingerprint "$_srt_tok"; then
            printf '%s' "$_srt_tok"
            return 0
        fi
    fi
    if [ -r /dev/urandom ]; then
        _srt_hex=$(dd if=/dev/urandom bs=32 count=1 2>/dev/null | od -v -b 2>/dev/null |
            while read -r _srt_off _srt_bytes; do
                for _srt_b in $_srt_bytes; do
                    printf '%02x' "0$_srt_b"
                done
            done)
        if sources_valid_fingerprint "$_srt_hex"; then
            printf '%s' "$_srt_hex"
            return 0
        fi
    fi
    return 1
}

sources_token_ttl() {
    _stt_ttl=${NACTOPUS_SOURCE_TOKEN_TTL:-300}
    case $_stt_ttl in ''|*[!0-9]*) _stt_ttl=300 ;; esac
    printf '%s' "$_stt_ttl"
}

sources_state_digest() {
    _ssd_list=$(sources_tmp_path state)
    : > "$_ssd_list" || return 1
    _ssd_src_hash='none'
    if [ -r "$SOURCES_FILE" ]; then
        _ssd_src_hash=$(sources_sha256_file "$SOURCES_FILE" 2>/dev/null || printf 'unreadable')
    fi
    printf 'sources %s\n' "$_ssd_src_hash" >> "$_ssd_list"
    if [ -d "$ROOT/packages" ]; then
        for _ssd_p in "$ROOT"/packages/*; do
            [ -d "$_ssd_p" ] || continue
            [ ! -L "$_ssd_p" ] || continue
            _ssd_id=${_ssd_p##*/}
            sources_valid_id "$_ssd_id" || continue
            _ssd_h='none:none'
            _ssd_mf_hash='none'
            _ssd_meta_hash='none'
            if [ -f "$_ssd_p/manifest.json" ] && [ ! -L "$_ssd_p/manifest.json" ]; then
                _ssd_mf_hash=$(sources_sha256_file "$_ssd_p/manifest.json" 2>/dev/null || printf 'unreadable')
            fi
            if [ -f "$_ssd_p/metadata.json" ] && [ ! -L "$_ssd_p/metadata.json" ]; then
                _ssd_meta_hash=$(sources_sha256_file "$_ssd_p/metadata.json" 2>/dev/null || printf 'unreadable')
            fi
            _ssd_h="${_ssd_mf_hash}:${_ssd_meta_hash}"
            _ssd_flags=''
            for _ssd_m in DISABLED INSTALLING QUARANTINED REBOOT_PENDING; do
                [ -e "$_ssd_p/$_ssd_m" ] && _ssd_flags="${_ssd_flags},$_ssd_m"
            done
            printf 'pkg %s %s%s\n' "$_ssd_id" "$_ssd_h" "$_ssd_flags" >> "$_ssd_list"
        done
    fi
    if [ -d "$ROOT/config" ]; then
        for _ssd_c in "$ROOT"/config/*.json; do
            [ -f "$_ssd_c" ] && [ ! -L "$_ssd_c" ] || continue
            _ssd_cid=${_ssd_c##*/}
            sources_valid_id "${_ssd_cid%.json}" || continue
            _ssd_ch=$(sources_sha256_file "$_ssd_c" 2>/dev/null || printf 'unreadable')
            printf 'config %s %s\n' "$_ssd_cid" "$_ssd_ch" >> "$_ssd_list"
        done
    fi
    LC_ALL=C sort "$_ssd_list" > "$_ssd_list.sorted" && mv -f "$_ssd_list.sorted" "$_ssd_list" || { rm -f "$_ssd_list" "$_ssd_list.sorted"; return 1; }
    _ssd_out=$(sources_sha256_file "$_ssd_list") || { rm -f "$_ssd_list"; return 1; }
    rm -f "$_ssd_list"
    printf '%s' "$_ssd_out"
}

# ---------------------------------------------------------------------------
# Bounded HTTPS fetch and signatures
# ---------------------------------------------------------------------------

# Sets _SF_CODE, _SF_HTTP, _SF_RETRY_AFTER, _SF_DETAIL. Returns 0 on 2xx.
sources_fetch_once() {
    _sfo_url=$1 _sfo_dest=$2 _sfo_max=$3 _sfo_time=${4:-30}
    _SF_CODE=''
    _SF_HTTP=''
    _SF_RETRY_AFTER=''
    _SF_DETAIL=''
    case $_sfo_max in ''|*[!0-9]*|0) _sfo_max=33554432 ;; esac
    case $_sfo_time in ''|*[!0-9]*|0) _sfo_time=30 ;; esac
    if [ -x "$ROOT/bin/curl" ]; then
        _sfo_curl=$ROOT/bin/curl
    else
        _sfo_curl=$(sources_find_cmd curl 2>/dev/null || :)
    fi
    if [ -z "$_sfo_curl" ]; then
        _SF_CODE=offline
        _SF_DETAIL='No HTTPS download tool is available.'
        return 1
    fi
    _sfo_dir=${_sfo_dest%/*}
    [ "$_sfo_dir" != "$_sfo_dest" ] || _sfo_dir=.
    mkdir -p "$_sfo_dir" 2>/dev/null || { _SF_CODE=offline; _SF_DETAIL='Cannot create download directory.'; return 1; }
    _sfo_hdr="${_sfo_dest}.hdr"
    _sfo_err="${_sfo_dest}.err"
    _sfo_wout="${_sfo_dest}.wout"
    rm -f "$_sfo_hdr" "$_sfo_err" "$_sfo_wout"
    _sfo_max_redirs=${NACTOPUS_SOURCE_MAX_REDIRS:-5}
    case $_sfo_max_redirs in ''|*[!0-9]*) _sfo_max_redirs=5 ;; esac
    _sfo_conn_timeout=${NACTOPUS_SOURCE_CONNECT_TIMEOUT:-10}
    case $_sfo_conn_timeout in ''|*[!0-9]*) _sfo_conn_timeout=10 ;; esac
    if [ -r "$ROOT/etc/ca-bundle.crt" ] && [ ! -L "$ROOT/etc/ca-bundle.crt" ]; then
        "$_sfo_curl" -sSLg --max-redirs "$_sfo_max_redirs" --max-filesize "$_sfo_max" \
            --connect-timeout "$_sfo_conn_timeout" --max-time "$_sfo_time" \
            --proto '=https' --proto-redir '=https' --cacert "$ROOT/etc/ca-bundle.crt" \
            -D "$_sfo_hdr" -w '%{http_code}' -o "$_sfo_dest" "$_sfo_url" > "$_sfo_wout" 2> "$_sfo_err"
    else
        "$_sfo_curl" -sSLg --max-redirs "$_sfo_max_redirs" --max-filesize "$_sfo_max" \
            --connect-timeout "$_sfo_conn_timeout" --max-time "$_sfo_time" \
            --proto '=https' --proto-redir '=https' \
            -D "$_sfo_hdr" -w '%{http_code}' -o "$_sfo_dest" "$_sfo_url" > "$_sfo_wout" 2> "$_sfo_err"
    fi
    _sfo_rc=$?
    _sfo_status=''
    if [ -r "$_sfo_hdr" ]; then
        _sfo_status=$(tr -d '\r' < "$_sfo_hdr" 2>/dev/null |
            sed -n 's/^HTTP[^ ]* \([0-9][0-9][0-9]\).*/\1/p' | tail -n 1)
    fi
    if [ -z "$_sfo_status" ] && [ -r "$_sfo_wout" ]; then
        _sfo_w=$(tr -d '\r\n ' < "$_sfo_wout" 2>/dev/null || :)
        case $_sfo_w in
            [0-9][0-9][0-9]) _sfo_status=$_sfo_w ;;
        esac
    fi
    if [ -n "$_sfo_status" ]; then
        _SF_HTTP=$_sfo_status
    elif [ "$_sfo_rc" -eq 0 ] && [ -f "$_sfo_dest" ]; then
        _SF_HTTP=200
        _sfo_status=200
    fi
    if [ -r "$_sfo_hdr" ]; then
        _sfo_ra=$(tr -d '\r' < "$_sfo_hdr" 2>/dev/null |
            sed -n 's/^[Rr][Ee][Tt][Rr][Yy]-[Aa][Ff][Tt][Ee][Rr]:[ 	]*//p' | tail -n 1)
        _sfo_ra=$(printf '%s' "$_sfo_ra" | sed 's/^[ 	]*//; s/[ 	]*$//')
        case $_sfo_ra in
            ''|*[!0-9]*) ;;
            *) _SF_RETRY_AFTER=$_sfo_ra ;;
        esac
    fi
    _sfo_cleanup() {
        rm -f "$_sfo_hdr" "$_sfo_err" "$_sfo_wout"
    }
    if [ "$_sfo_rc" -ne 0 ]; then
        rm -f "$_sfo_dest"
        case $_sfo_rc in
            28)
                _SF_CODE=timeout
                _SF_DETAIL='The source request timed out.' ;;
            35|51|53|54|58|59|60|64|66|77|80|82|83|90|91)
                _SF_CODE=tls
                _SF_DETAIL='TLS certificate or handshake validation failed.' ;;
            63)
                _SF_CODE=too_large
                _SF_DETAIL='The download exceeded the configured size limit.' ;;
            3)
                _SF_CODE=invalid_input
                _SF_DETAIL='The source URL is malformed.' ;;
            47)
                _SF_CODE=http
                _SF_DETAIL='Too many redirects.' ;;
            1)
                if [ -r "$_sfo_err" ] && grep -Ei 'redirect|protocol|scheme' "$_sfo_err" >/dev/null 2>&1; then
                    _SF_CODE=http
                    _SF_DETAIL='Only HTTPS redirects are allowed.'
                elif [ -z "$_sfo_status" ]; then
                    # Compatibility with simple fetch mocks that exit 1 for missing assets.
                    _SF_CODE=not_found
                    _SF_DETAIL='The requested source asset was not found.'
                else
                    _SF_CODE=http
                    _SF_DETAIL='The source request failed.'
                fi ;;
            *)
                case $_sfo_status in
                    404|410) _SF_CODE=not_found; _SF_DETAIL='The requested source asset was not found.' ;;
                    429) _SF_CODE=rate_limited; _SF_DETAIL='The source server rate limited the request.' ;;
                    413) _SF_CODE=too_large; _SF_DETAIL='The source asset exceeded the server size limit.' ;;
                    408|504) _SF_CODE=timeout; _SF_DETAIL='The source request timed out.' ;;
                    *)
                        if [ -n "$_sfo_status" ] && [ "$_sfo_status" -ge 400 ] 2>/dev/null; then
                            _SF_CODE=http
                            _SF_DETAIL='The source request failed.'
                        else
                            _SF_CODE=offline
                            _SF_DETAIL='The source host could not be reached.'
                        fi ;;
                esac ;;
        esac
        _sfo_cleanup
        return 1
    fi
    if [ -n "$_sfo_status" ]; then
        case $_sfo_status in
            2[0-9][0-9])
                ;;
            404|410)
                _SF_CODE=not_found
                _SF_DETAIL='The requested source asset was not found.'
                rm -f "$_sfo_dest"
                _sfo_cleanup
                return 1 ;;
            429)
                _SF_CODE=rate_limited
                _SF_DETAIL='The source server rate limited the request.'
                rm -f "$_sfo_dest"
                _sfo_cleanup
                return 1 ;;
            403)
                if [ -n "$_SF_RETRY_AFTER" ]; then
                    _SF_CODE=rate_limited
                    _SF_DETAIL='The source server rate limited the request.'
                else
                    _SF_CODE=http
                    _SF_DETAIL='The source server refused the request (HTTP 403).'
                fi
                rm -f "$_sfo_dest"
                _sfo_cleanup
                return 1 ;;
            413)
                _SF_CODE=too_large
                _SF_DETAIL='The source asset exceeded the server size limit.'
                rm -f "$_sfo_dest"
                _sfo_cleanup
                return 1 ;;
            408|504)
                _SF_CODE=timeout
                _SF_DETAIL='The source request timed out.'
                rm -f "$_sfo_dest"
                _sfo_cleanup
                return 1 ;;
            *)
                _SF_CODE=http
                _SF_DETAIL='The source server returned an HTTP error.'
                rm -f "$_sfo_dest"
                _sfo_cleanup
                return 1 ;;
        esac
    fi
    if [ ! -f "$_sfo_dest" ]; then
        _SF_CODE=offline
        _SF_DETAIL='The source returned no data.'
        _sfo_cleanup
        return 1
    fi
    _sfo_size=$(wc -c < "$_sfo_dest" | tr -d ' ')
    case $_sfo_size in ''|*[!0-9]*) _sfo_size=0 ;; esac
    if [ "$_sfo_size" -gt "$_sfo_max" ] 2>/dev/null; then
        _SF_CODE=too_large
        _SF_DETAIL='The download exceeded the configured size limit.'
        rm -f "$_sfo_dest"
        _sfo_cleanup
        return 1
    fi
    _sfo_cleanup
    return 0
}

sources_error_advice() {
    _sea_code=$1
    _sea_retry=$2
    case $_sea_code in
        offline) printf 'Check connectivity and retry.' ;;
        timeout) printf 'Check connectivity and retry.' ;;
        tls) printf 'Check the clock, CA bundle and source URL before retrying.' ;;
        not_found) printf "Check the publisher's release or enter an explicit catalog URL." ;;
        rate_limited)
            if [ -n "$_sea_retry" ]; then
                printf 'Retry after %s seconds.' "$_sea_retry"
            else
                printf 'Wait before retrying.'
            fi ;;
        http) printf 'Retry later; if it persists, check the publisher status.' ;;
        too_large) printf 'Use a smaller catalog or raise the configured bounded limit.' ;;
        invalid_catalog) printf 'Ask the publisher to fix the catalog and retry.' ;;
        unsigned) printf 'Use a signed feed with a published publisher.pub, or a pinned legacy key.' ;;
        key_changed) printf 'Verify the new fingerprint independently and re-enroll deliberately.' ;;
        bad_signature) printf 'Do not trust this response; retry or contact the publisher.' ;;
        invalid_input) printf 'Fix the source URL and retry.' ;;
        *) printf 'Retry later.' ;;
    esac
}

sources_error_message() {
    _sem_code=$1 _sem_http=$2 _sem_detail=$3 _sem_url=${4:-}
    _sem_advice=$(sources_error_advice "$_sem_code" "${_sem_retry:-}")
    _sem_msg="$_sem_detail"
    if [ -n "$_sem_http" ]; then
        _sem_msg="$_sem_msg (HTTP $_sem_http)"
    fi
    if [ "$_sem_code" = not_found ]; then
        case $_sem_url in
            https://github.com/*/releases/latest/download/nactopus.json)
                _sem_msg='nactopus.json was not found in the latest release.'
                [ -z "$_sem_http" ] || _sem_msg="$_sem_msg (HTTP $_sem_http)" ;;
        esac
    fi
    printf '%s %s' "$_sem_msg" "$_sem_advice"
}

sources_error_data_json() {
    _sed_code=$1 _sed_http=$2 _sed_retry=$3 _sed_detail=$4
    _sed_http_json=null
    case $_sed_http in ''|*[!0-9]*) ;; *) _sed_http_json=$_sed_http ;; esac
    _sed_retry_json=null
    case $_sed_retry in ''|*[!0-9]*) ;; *) _sed_retry_json=$_sed_retry ;; esac
    _sed_advice=$(sources_error_advice "$_sed_code" "$_sed_retry")
    sources_require_jq || return 1
    "$JQ" -cn --arg code "$_sed_code" --argjson http "$_sed_http_json" \
        --argjson retry "$_sed_retry_json" --arg advice "$_sed_advice" \
        --arg detail "$_sed_detail" '
        {http_status:$http, retry_after:$retry, retry_advice:$advice,
         detail:$detail, code:$code}'
}

sources_emit_result() {
    _ser_ok=$1 _ser_code=$2 _ser_msg=$3 _ser_data=$4
    sources_require_jq || return 1
    "$JQ" -cn --argjson ok "$_ser_ok" --arg code "$_ser_code" \
        --arg msg "$_ser_msg" --argjson data "$_ser_data" \
        '{ok:$ok,code:$code,message:$msg,data:$data}'
}

sources_emit_error() {
    _see_code=$1 _see_msg=$2 _see_http=${3:-} _see_retry=${4:-} _see_detail=${5:-}
    sources_require_jq || return 1
    if [ -z "$_see_detail" ]; then
        _see_detail=$_see_msg
    fi
    _see_data=$(sources_error_data_json "$_see_code" "$_see_http" "$_see_retry" "$_see_detail") || return 1
    sources_emit_result false "$_see_code" "$_see_msg" "$_see_data" || :
    return 1
}

sources_set_bundle_error() {
    _sbe_code=$1 _sbe_http=${2:-} _sbe_detail=${3:-} _sbe_retry=${4:-}
    if [ "$_sbe_code" = not_found ]; then
        case ${_BUNDLE_URL:-} in
            https://github.com/*/releases/latest/download/nactopus.json)
                _sbe_detail='nactopus.json was not found in the latest release.' ;;
        esac
    fi
    _BUNDLE_CODE=$_sbe_code
    _BUNDLE_HTTP=$_sbe_http
    _BUNDLE_RETRY_AFTER=$_sbe_retry
    _BUNDLE_DETAIL=$_sbe_detail
    _sem_retry=$_sbe_retry
    _BUNDLE_MSG=$(sources_error_message "$_sbe_code" "$_sbe_http" "$_sbe_detail" "${_BUNDLE_URL:-}")
}

sources_verify_sig() {
    _svs_key=$1 _svs_sig=$2 _svs_file=$3
    [ -f "$_svs_key" ] && [ -f "$_svs_sig" ] && [ -f "$_svs_file" ] || return 1
    sources_has_cmd openssl || return 1
    openssl dgst -sha256 -verify "$_svs_key" -signature "$_svs_sig" "$_svs_file" >/dev/null 2>&1
}

# Fetch catalog + sibling publisher.pub + catalog.sig as a unit and verify.
# MODE: preview (may verify with freshly fetched key for approval), sync
# (unpinned signed feeds stay browse-only). Sets _BUNDLE_* globals.
sources_fetch_bundle() {
    _sfb_mode=$1 _sfb_id=$2 _sfb_url=$3 _sfb_dir=$4
    _BUNDLE_URL=$_sfb_url
    _BUNDLE_CATALOG=''
    _BUNDLE_KEY=''
    _BUNDLE_PUB_SOURCE=''
    _BUNDLE_FINGERPRINT=''
    _BUNDLE_VERIFIED=false
    _BUNDLE_CATALOG_SHA=''
    _BUNDLE_CODE=''
    _BUNDLE_HTTP=''
    _BUNDLE_RETRY_AFTER=''
    _BUNDLE_DETAIL=''
    _BUNDLE_MSG=''
    _sfb_dir=${_sfb_dir%/}
    rm -rf "$_sfb_dir"
    mkdir -p "$_sfb_dir" || {
        sources_set_bundle_error offline '' 'Cannot create source staging directory.'
        return 1
    }
    chmod 700 "$_sfb_dir" 2>/dev/null || :
    _sfb_max=${NACTOPUS_SOURCE_MAX_BYTES:-${NACTOPUS_MAX_DOWNLOAD_BYTES:-33554432}}
    case $_sfb_max in ''|*[!0-9]*|0) _sfb_max=33554432 ;; esac
    _sfb_key_max=${NACTOPUS_SOURCE_KEY_MAX_BYTES:-1048576}
    case $_sfb_key_max in ''|*[!0-9]*|0) _sfb_key_max=1048576 ;; esac
    _sfb_timeout=${NACTOPUS_SOURCE_TIMEOUT:-30}
    case $_sfb_timeout in ''|*[!0-9]*|0) _sfb_timeout=30 ;; esac
    _sfb_catalog_url=$_sfb_url
    _sfb_sig_url="${_sfb_catalog_url}.sig"
    _sfb_pub_url=''
    case $_sfb_catalog_url in
        */*) _sfb_pub_url="${_sfb_catalog_url%/*}/publisher.pub" ;;
    esac
    _sfb_latest=false
    case $_sfb_catalog_url in
        https://github.com/*/releases/latest/download/nactopus.json) _sfb_latest=true ;;
    esac
    _sfb_attempts=1
    [ "$_sfb_latest" = true ] && _sfb_attempts=2
    _sfb_try=1
    while [ "$_sfb_try" -le "$_sfb_attempts" ]; do
        rm -f "$_sfb_dir/catalog.json" "$_sfb_dir/publisher.pub" "$_sfb_dir/catalog.sig"
        rm -rf "$_sfb_dir/remote" "$_sfb_dir/pin"
        mkdir -p "$_sfb_dir/remote" "$_sfb_dir/pin"
        if ! sources_fetch_once "$_sfb_catalog_url" "$_sfb_dir/catalog.json" "$_sfb_max" "$_sfb_timeout"; then
            sources_set_bundle_error "$_SF_CODE" "$_SF_HTTP" "$_SF_DETAIL" "$_SF_RETRY_AFTER"
            return 1
        fi
        _sfb_cat_http=$_SF_HTTP
        _sfb_pub_ok=false
        if [ -n "$_sfb_pub_url" ]; then
            if sources_fetch_once "$_sfb_pub_url" "$_sfb_dir/remote/publisher.pub" "$_sfb_key_max" "$_sfb_timeout"; then
                _sfb_pub_ok=true
            elif [ "$_SF_CODE" != not_found ]; then
                sources_set_bundle_error "$_SF_CODE" "$_SF_HTTP" "$_SF_DETAIL" "$_SF_RETRY_AFTER"
                return 1
            fi
        fi
        _sfb_sig_ok=false
        if sources_fetch_once "$_sfb_sig_url" "$_sfb_dir/remote/catalog.sig" "$_sfb_key_max" "$_sfb_timeout"; then
            _sfb_sig_ok=true
        elif [ "$_SF_CODE" != not_found ]; then
            sources_set_bundle_error "$_SF_CODE" "$_SF_HTTP" "$_SF_DETAIL" "$_SF_RETRY_AFTER"
            return 1
        fi
        rm -f "$_sfb_dir/remote/catalog.sig.hdr" "$_sfb_dir/remote/catalog.sig.err" "$_sfb_dir/remote/catalog.sig.wout" \
            "$_sfb_dir/remote/publisher.pub.hdr" "$_sfb_dir/remote/publisher.pub.err" "$_sfb_dir/remote/publisher.pub.wout" \
            "$_sfb_dir/catalog.json.hdr" "$_sfb_dir/catalog.json.err" "$_sfb_dir/catalog.json.wout"
        _sfb_pin=$(source_key_file "$_sfb_id")
        _sfb_pin_fp=''
        _sfb_remote_fp=''
        if [ -n "$_sfb_pin" ]; then
            _sfb_pin_fp=$(sources_pem_fingerprint "$_sfb_pin" 2>/dev/null || :)
            if [ -z "$_sfb_pin_fp" ]; then
                sources_set_bundle_error bad_signature "$_sfb_cat_http" 'Pinned public key is not a valid PEM public key.'
                return 1
            fi
        fi
        if [ "$_sfb_pub_ok" = true ]; then
            _sfb_remote_fp=$(sources_pem_fingerprint "$_sfb_dir/remote/publisher.pub" 2>/dev/null || :)
            if [ -z "$_sfb_remote_fp" ]; then
                sources_set_bundle_error bad_signature "$_sfb_cat_http" 'Publisher public key is not a valid PEM public key.'
                return 1
            fi
        fi
        if [ -n "$_sfb_pin_fp" ] && [ -n "$_sfb_remote_fp" ] && [ "$_sfb_pin_fp" != "$_sfb_remote_fp" ]; then
            sources_set_bundle_error key_changed "$_sfb_cat_http" 'Publisher key fingerprint differs from the pinned key.'
            return 1
        fi
        _sfb_selected_key=''
        _sfb_fp=''
        _sfb_pub_source=''
        if [ -n "$_sfb_pin_fp" ]; then
            _sfb_selected_key=$_sfb_pin
            _sfb_fp=$_sfb_pin_fp
            _sfb_pub_source=pin
        elif [ -n "$_sfb_remote_fp" ]; then
            _sfb_selected_key=$_sfb_dir/remote/publisher.pub
            _sfb_fp=$_sfb_remote_fp
            _sfb_pub_source=remote
        fi
        _sfb_verified=false
        if [ -n "$_sfb_selected_key" ]; then
            if [ "$_sfb_sig_ok" != true ]; then
                if [ "$_sfb_latest" = true ] && [ "$_sfb_try" -lt "$_sfb_attempts" ]; then
                    _sfb_try=$((_sfb_try + 1))
                    continue
                fi
                sources_set_bundle_error unsigned "$_sfb_cat_http" 'Catalog signature is missing.'
                return 1
            fi
            if ! sources_verify_sig "$_sfb_selected_key" "$_sfb_dir/remote/catalog.sig" "$_sfb_dir/catalog.json"; then
                if [ "$_sfb_latest" = true ] && [ "$_sfb_try" -lt "$_sfb_attempts" ]; then
                    _sfb_try=$((_sfb_try + 1))
                    continue
                fi
                sources_set_bundle_error bad_signature "$_sfb_cat_http" 'Catalog signature did not verify against the publisher key.'
                return 1
            fi
            if [ "$_sfb_mode" = sync ] && [ -z "$_sfb_pin_fp" ]; then
                # Unpinned signed feeds can be browsed but are not trusted as
                # verified until explicitly approved and pinned.
                _sfb_verified=false
                _sfb_fp=''
                _sfb_pub_source=unpinned
            else
                _sfb_verified=true
            fi
        else
            if [ "$_sfb_sig_ok" = true ]; then
                if [ "$_sfb_latest" = true ] && [ "$_sfb_try" -lt "$_sfb_attempts" ]; then
                    _sfb_try=$((_sfb_try + 1))
                    continue
                fi
                sources_set_bundle_error unsigned "$_sfb_cat_http" 'Publisher public key is missing; the catalog signature cannot be verified.'
                return 1
            fi
            _sfb_verified=false
            _sfb_fp=''
            _sfb_pub_source=none
        fi
        _sfb_sha=$(sources_sha256_file "$_sfb_dir/catalog.json") || {
            sources_set_bundle_error offline "$_sfb_cat_http" 'Cannot hash downloaded catalog.'
            return 1
        }
        _BUNDLE_CATALOG=$_sfb_dir/catalog.json
        _BUNDLE_KEY=$_sfb_selected_key
        _BUNDLE_PUB_SOURCE=$_sfb_pub_source
        _BUNDLE_FINGERPRINT=$_sfb_fp
        _BUNDLE_VERIFIED=$_sfb_verified
        _BUNDLE_CATALOG_SHA=$_sfb_sha
        _BUNDLE_HTTP=$_sfb_cat_http
        if [ -n "$_sfb_selected_key" ] && [ -f "$_sfb_dir/remote/publisher.pub" ]; then
            _BUNDLE_REMOTE_PUB=$_sfb_dir/remote/publisher.pub
        else
            _BUNDLE_REMOTE_PUB=''
        fi
        rm -rf "$_sfb_dir/pin"
        return 0
    done
    sources_set_bundle_error bad_signature "$_sfb_cat_http" 'Catalog signature did not verify after latest-pair retry.'
    return 1
}

# ---------------------------------------------------------------------------
# Source IDs and bindings
# ---------------------------------------------------------------------------

sources_origin_bound() {
    _sob_id=$1
    _sob_url=$2
    _sob_ident=$(sources_identity "$_sob_url")
    # Bindings in sources.json (preserved across removal).
    _sob_bind=$("$JQ" -r --arg id "$_sob_id" 'if (.bindings | type) == "object" then (.bindings[$id] // "") else "" end' "$SOURCES_FILE" 2>/dev/null || :)
    if [ -n "$_sob_bind" ] && [ "$_sob_bind" != "$_sob_ident" ]; then
        return 0
    fi
    # Installed packages keep their original source binding.
    for _sob_meta in "$ROOT"/packages/*/metadata.json "$ROOT"/packages/*/manifest.json; do
        [ -f "$_sob_meta" ] || continue
        if "$JQ" -e --arg id "$_sob_id" --arg ident "$_sob_ident" '
            (.source_id == $id) and
            (($ident) as $cur |
             ((.source_url // "") as $u |
              ($u | if test("\\Ahttps://github\\.com/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+(/.*)?\\z") or
                        test("\\Ahttps://raw\\.githubusercontent\\.com/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+(/.*)?\\z")
                    then (split("/")[3:5] | join("/") | ascii_downcase) as $r | "github:" + $r
                    else . end) != $cur))
        ' "$_sob_meta" >/dev/null 2>&1; then
            return 0
        fi
    done
    return 1
}

source_id_taken() {
    _sit_id=$1 _sit_url=$2
    [ -r "$SOURCES_FILE" ] && "$JQ" -e --arg id "$_sit_id" 'any(.sources[]; .id == $id)' "$SOURCES_FILE" >/dev/null 2>&1 && return 0
    sources_origin_bound "$_sit_id" "$_sit_url" && return 0
    return 1
}

derive_source_id() {
    _dsi_url=$1
    sources_require_jq || return 1
    _dsi_base=''
    case $_dsi_url in
        https://github.com/*)
            _dsi_rest=${_dsi_url#https://github.com/}
            _dsi_owner=${_dsi_rest%%/*}
            _dsi_rest2=${_dsi_rest#*/}
            _dsi_repo=${_dsi_rest2%%/*}
            _dsi_seed="${_dsi_owner}/${_dsi_repo}" ;;
        https://raw.githubusercontent.com/*)
            _dsi_rest=${_dsi_url#https://raw.githubusercontent.com/}
            _dsi_owner=${_dsi_rest%%/*}
            _dsi_rest2=${_dsi_rest#*/}
            _dsi_repo=${_dsi_rest2%%/*}
            _dsi_seed="${_dsi_owner}/${_dsi_repo}" ;;
        *)
            _dsi_seed=$_dsi_url ;;
    esac
    _dsi_base=$("$JQ" -nr --arg s "$_dsi_seed" '
        $s | ascii_downcase | gsub("[^a-z0-9]+"; "_") | gsub("^_|_$"; "") |
        if test("^[a-z]") and . != "official" and . != "nactopus" then . else "src_" + . end | .[0:56]') || return 1
    [ -n "$_dsi_base" ] || _dsi_base=src
    _dsi_candidate=$_dsi_base
    _dsi_num=1
    while source_id_taken "$_dsi_candidate" "$_dsi_url"; do
        _dsi_num=$((_dsi_num + 1))
        _dsi_candidate="${_dsi_base}_${_dsi_num}"
        [ "${#_dsi_candidate}" -le 64 ] || {
            _dsi_candidate=$(printf '%s' "$_dsi_base" | cut -c1-48)"_${_dsi_num}"
        }
    done
    sources_valid_id "$_dsi_candidate" || return 1
    printf '%s\n' "$_dsi_candidate"
}

sources_duplicate_url() {
    _sdu_url=$1
    _sdu_ident=$(sources_identity "$_sdu_url")
    _sdu_n=$("$JQ" -r '.sources | length' "$SOURCES_FILE" 2>/dev/null || printf '0')
    _sdu_i=0
    while [ "$_sdu_i" -lt "$_sdu_n" ]; do
        _sdu_u=$("$JQ" -r --argjson i "$_sdu_i" '.sources[$i].url // ""' "$SOURCES_FILE" 2>/dev/null || :)
        if [ -n "$_sdu_u" ] && [ "$(sources_identity "$_sdu_u")" = "$_sdu_ident" ]; then
            return 0
        fi
        _sdu_i=$((_sdu_i + 1))
    done
    return 1
}

# ---------------------------------------------------------------------------
# Preview / confirm / legacy add
# ---------------------------------------------------------------------------

sources_cleanup_dir() {
    [ -n "${1:-}" ] && rm -rf "$1"
}

sources_find_source_by_identity() {
    _sfsi_ident=$1
    _sfsi_n=$("$JQ" -r '.sources | length' "$SOURCES_FILE" 2>/dev/null || printf '0')
    _sfsi_i=0
    while [ "$_sfsi_i" -lt "$_sfsi_n" ]; do
        _sfsi_id=$("$JQ" -r --argjson i "$_sfsi_i" '.sources[$i].id // ""' "$SOURCES_FILE" 2>/dev/null || :)
        _sfsi_url=$("$JQ" -r --argjson i "$_sfsi_i" '.sources[$i].url // ""' "$SOURCES_FILE" 2>/dev/null || :)
        if [ -n "$_sfsi_url" ] && [ "$(sources_identity "$_sfsi_url")" = "$_sfsi_ident" ]; then
            printf '%s\t%s' "$_sfsi_id" "$_sfsi_url"
            return 0
        fi
        _sfsi_i=$((_sfsi_i + 1))
    done
    return 1
}

sources_preview_impl() {
    _sp_url_raw=$1
    _sp_name_override=${2:-}
    ensure_sources_file || {
        sources_emit_error invalid_input 'Cannot initialize sources storage.' >/dev/null
        return 1
    }
    if ! normalize_source_url "$_sp_url_raw" >/dev/null 2>&1; then
        _sp_reason=${_SOURCES_NORM_ERROR:-Invalid source URL.}
        _sp_msg="$_sp_reason $(sources_error_advice invalid_input)"
        sources_emit_error invalid_input "$_sp_msg" '' '' "$_sp_reason"
        return 1
    fi
    _sp_url=$(normalize_source_url "$_sp_url_raw") || return 1
    _sp_reapprove=false
    _sp_existing_id=''
    if _sp_dup_entry=$(sources_find_source_by_identity "$(sources_identity "$_sp_url")"); then
        _sp_dup_id=${_sp_dup_entry%%	*}
        _sp_dup_url=${_sp_dup_entry#*	}
        _sp_dup_key=$(source_key_file "$_sp_dup_id")
        if [ -n "$_sp_dup_key" ]; then
            _sp_probe=$(sources_tmp_path dup_probe)
            if ! sources_fetch_bundle preview "$_sp_dup_id" "$_sp_dup_url" "$_sp_probe"; then
                if [ "$_BUNDLE_CODE" = key_changed ] || [ "$_BUNDLE_CODE" = bad_signature ] || [ "$_BUNDLE_CODE" = unsigned ]; then
                    _sp_code=$_BUNDLE_CODE
                    _sp_http=$_BUNDLE_HTTP
                    _sp_retry=$_BUNDLE_RETRY_AFTER
                    _sp_detail=$_BUNDLE_DETAIL
                    _sp_msg=$_BUNDLE_MSG
                    sources_cleanup_dir "$_sp_probe"
                    sources_emit_error "$_sp_code" "$_sp_msg" "$_sp_http" "$_sp_retry" "$_sp_detail"
                    return 1
                fi
            fi
            sources_cleanup_dir "$_sp_probe"
        fi
        # Existing untrusted unsigned third-party sources can be previewed for
        # explicit one-time reapproval bound to their canonical URL.
        _sp_can_reapprove=false
        if [ -z "$_sp_dup_key" ] && [ "$_sp_dup_id" != official ] && [ "$_sp_dup_id" != nactopus ] && [ "$_sp_dup_url" = "$_sp_url" ]; then
            sources_record_policy "$_sp_dup_id"
            if [ "$_SRP_OFFICIAL" = false ] && [ "$_SRP_SPOOF_OFFICIAL" != true ] &&
                [ "$_SRP_CANONICAL" = true ] && [ "$_SRP_AUTHORIZED_UNSIGNED" != true ]; then
                _sp_dup_verified=$(sources_status_verified_now "$_sp_dup_id")
                _sp_dup_code=$(sources_status_get "$_sp_dup_id" error_code)
                case $_sp_dup_code in
                    bad_signature|key_changed|unsigned) ;;
                    *)
                        if [ "$_sp_dup_verified" != true ]; then
                            _sp_can_reapprove=true
                        fi ;;
                esac
            fi
        fi
        if [ "$_sp_can_reapprove" = true ]; then
            _sp_reapprove=true
            _sp_existing_id=$_sp_dup_id
        else
            sources_emit_error invalid_input 'Source is already configured.' '' '' 'Duplicate source URL.'
            return 1
        fi
    fi
    if [ "$_sp_reapprove" = true ]; then
        _sp_id=$_sp_existing_id
    else
        _sp_id=$(derive_source_id "$_sp_url") || {
            sources_emit_error invalid_input 'Cannot derive a source ID.' '' '' 'Cannot derive a source ID.'
            return 1
        }
    fi
    _sp_dir=$(sources_tmp_path preview)
    if ! sources_fetch_bundle preview "$_sp_id" "$_sp_url" "$_sp_dir"; then
        _sp_code=$_BUNDLE_CODE
        _sp_http=$_BUNDLE_HTTP
        _sp_retry=$_BUNDLE_RETRY_AFTER
        _sp_detail=$_BUNDLE_DETAIL
        _sp_msg=$_BUNDLE_MSG
        sources_cleanup_dir "$_sp_dir"
        sources_emit_error "$_sp_code" "$_sp_msg" "$_sp_http" "$_sp_retry" "$_sp_detail"
        return 1
    fi
    if ! sources_index_ok "$_sp_dir/catalog.json"; then
        rm -rf "$_sp_dir"
        _sp_detail='Catalog is not a valid Nactopus v1 catalog.'
        _sp_msg=$(sources_error_message invalid_catalog "$_BUNDLE_HTTP" "$_sp_detail" "$_sp_url")
        sources_emit_error invalid_catalog "$_sp_msg" "$_BUNDLE_HTTP" '' "$_sp_detail"
        return 1
    fi
    _sp_count=$("$JQ" -r '.packages | length' "$_sp_dir/catalog.json")
    _sp_cat_name=$("$JQ" -r '
        (.repo.name // "") as $n | (.repo.maintainer // "") as $m |
        if ($n | type) == "string" and ($n | length) > 0 then $n
        elif ($m | type) == "string" and ($m | length) > 0 then $m
        else empty end' "$_sp_dir/catalog.json" 2>/dev/null || :)
    if [ -n "$_sp_name_override" ]; then
        _sp_name=$_sp_name_override
    elif [ -n "$_sp_cat_name" ]; then
        _sp_name=$_sp_cat_name
    else
        _sp_name=$_sp_id
    fi
    _sp_verified=$_BUNDLE_VERIFIED
    _sp_fp=$_BUNDLE_FINGERPRINT
    _sp_sha=$_BUNDLE_CATALOG_SHA
    _sp_builtin_official=false
    if [ "$_sp_id" = official ] && [ "$_sp_url" = "$SOURCES_OFFICIAL_DEMO_URL" ]; then
        _sp_builtin_official=true
    fi
    _sp_trusted_unsigned=false
    _sp_install_allowed=false
    if [ "$_sp_verified" = true ]; then
        _sp_install_allowed=true
    elif [ "$_sp_builtin_official" = true ]; then
        _sp_trusted_unsigned=true
        _sp_install_allowed=true
    elif "$JQ" -e --arg u "$_sp_url" '
        (.unsigned_approvals | type) == "object" and .unsigned_approvals[$u] == true
    ' "$SOURCES_FILE" >/dev/null 2>&1; then
        _sp_trusted_unsigned=true
        _sp_install_allowed=true
    fi
    _sp_pin_state=$(sources_pin_state "$_sp_id")
    _sp_pin_key=$(source_key_file "$_sp_id")
    _sp_pin_fp=''
    if [ -n "$_sp_pin_key" ]; then
        _sp_pin_fp=$(sources_pem_fingerprint "$_sp_pin_key" 2>/dev/null || :)
    fi
    _sp_installed_digest=$(sources_state_digest) || _sp_installed_digest='unknown'
    _sp_boot=$(sources_boot_id)
    _sp_now=$(sources_now_epoch)
    case $_sp_now in ''|*[!0-9]*) _sp_now=0 ;; esac
    _sp_ttl=$(sources_token_ttl)
    _sp_expires=$((_sp_now + _sp_ttl))
    _sp_token=$(sources_random_token) || {
        rm -rf "$_sp_dir"
        sources_emit_error offline 'Cannot generate a preview token.' '' '' 'No secure random source is available.'
        return 1
    }
    _sp_tok_file="$SOURCES_TOKEN_DIR/$_sp_token.json"
    _sp_tok_tmp="$SOURCES_TOKEN_DIR/.tmp.$$.$_sp_token"
    if ! sources_require_jq || ! "$JQ" -n \
        --arg token "$_sp_token" \
        --argjson created "$_sp_now" \
        --argjson expires "$_sp_expires" \
        --argjson ttl "$_sp_ttl" \
        --arg url "$_sp_url" \
        --arg input "$_sp_url_raw" \
        --arg source_id "$_sp_id" \
        --arg name "$_sp_name" \
        --argjson count "$_sp_count" \
        --arg fingerprint "$_sp_fp" \
        --argjson verified "$_sp_verified" \
        --arg catalog_sha256 "$_sp_sha" \
        --arg pin_state "$_sp_pin_state" \
        --arg pin_fingerprint "$_sp_pin_fp" \
        --arg installed_digest "$_sp_installed_digest" \
        --arg boot_id "$_sp_boot" \
        --argjson existing "$_sp_reapprove" \
        '{
            token:$token, created:$created, expires:$expires, ttl:$ttl,
            url:$url, input:$input, source_id:$source_id,
            name:$name, count:$count,
            fingerprint:(if $fingerprint == "" then null else $fingerprint end),
            verified:$verified,
            catalog_sha256:$catalog_sha256,
            pin_state:$pin_state,
            pin_fingerprint:(if $pin_fingerprint == "" then null else $pin_fingerprint end),
            installed_digest:$installed_digest,
            boot_id:$boot_id,
            existing:$existing
        }' > "$_sp_tok_tmp"; then
        rm -f "$_sp_tok_tmp"
        rm -rf "$_sp_dir"
        sources_emit_error offline 'Cannot create a preview token.' '' '' 'Cannot write preview token.'
        return 1
    fi
    chmod 600 "$_sp_tok_tmp" 2>/dev/null || :
    mv -f "$_sp_tok_tmp" "$_sp_tok_file" || {
        rm -f "$_sp_tok_tmp"
        rm -rf "$_sp_dir"
        sources_emit_error offline 'Cannot save a preview token.' '' '' 'Cannot save preview token.'
        return 1
    }
    # Opportunistically clear expired token files.
    for _sp_old in "$SOURCES_TOKEN_DIR"/*.json; do
        [ -f "$_sp_old" ] || continue
        [ "$_sp_old" != "$_sp_tok_file" ] || continue
        _sp_old_exp=$("$JQ" -r '.expires // 0' "$_sp_old" 2>/dev/null || printf '0')
        case $_sp_old_exp in ''|*[!0-9]*) _sp_old_exp=0 ;; esac
        if [ "$_sp_now" -ge "$_sp_old_exp" ] 2>/dev/null; then
            rm -f "$_sp_old"
        fi
    done
    rm -rf "$_sp_dir"
    _sp_fp_json=null
    sources_valid_fingerprint "$_sp_fp" && _sp_fp_json="\"$_sp_fp\""
    _sp_data=$("$JQ" -cn \
        --arg token "$_sp_token" \
        --arg url "$_sp_url" \
        --arg name "$_sp_name" \
        --argjson count "$_sp_count" \
        --argjson fingerprint "$_sp_fp_json" \
        --argjson verified "$_sp_verified" \
        --argjson trusted_unsigned "$_sp_trusted_unsigned" \
        --argjson install_allowed "$_sp_install_allowed" \
        --argjson existing "$_sp_reapprove" \
        '{preview_token:$token,url:$url,name:$name,count:$count,fingerprint:$fingerprint,verified:$verified,trusted_unsigned:$trusted_unsigned,install_allowed:$install_allowed,existing:$existing,reapprove:$existing}')
    sources_emit_result true ok 'Preview ready.' "$_sp_data"
}

# Public preview handler.
source_preview() {
    [ $# -eq 1 ] || { sources_emit_error invalid_input 'Usage: source-preview URL' '' '' 'Expected one URL argument.'; return 1; }
    sources_preview_impl "$1"
}

# Public confirmation handler. Unsigned third-party approval requires the
# explicit NACTOPUS_APPROVE_UNSIGNED=1 environment variable at confirmation.
source_confirm() {
    if [ $# -lt 2 ] || [ $# -gt 3 ]; then
        sources_emit_error invalid_input 'Usage: source-confirm URL TOKEN FINGERPRINT' '' '' 'Missing source confirmation argument.'
        return 1
    fi
    _sc_env_approve=0
    [ "${NACTOPUS_APPROVE_UNSIGNED:-}" = "1" ] && _sc_env_approve=1
    sources_confirm_impl "$1" "$2" "${3:-}" "$_sc_env_approve"
}

sources_confirm_impl() {
    _sc_url_raw=${1:-}
    _sc_token=${2:-}
    _sc_fp=${3:-}
    _sc_env_approve=${4:-0}
    if [ -z "$_sc_url_raw" ] || [ -z "$_sc_token" ]; then
        sources_emit_error invalid_input 'Usage: source-confirm URL TOKEN FINGERPRINT' '' '' 'Missing source confirmation argument.'
        return 1
    fi
    ensure_sources_file || {
        sources_emit_error invalid_input 'Cannot initialize sources storage.' '' '' 'Cannot initialize sources.'
        return 1
    }
    if ! normalize_source_url "$_sc_url_raw" >/dev/null 2>&1; then
        _sc_reason=${_SOURCES_NORM_ERROR:-Invalid source URL.}
        sources_emit_error invalid_input "$_sc_reason $(sources_error_advice invalid_input)" '' '' "$_sc_reason"
        return 1
    fi
    _sc_url=$(normalize_source_url "$_sc_url_raw") || return 1
    case $_sc_token in
        ''|*[!A-Za-z0-9_-]*)
            sources_emit_error invalid_token 'Invalid preview token.' '' '' 'Malformed preview token.'
            return 1 ;;
    esac
    if ! sources_lock_acquire; then
        sources_emit_error invalid_input 'Another source operation is in progress.' '' '' 'Could not acquire mutation lock.'
        return 1
    fi
    _sc_fail() {
        _sc_fail_code=$1 _sc_fail_msg=$2 _sc_fail_http=${3:-} _sc_fail_retry=${4:-} _sc_fail_detail=${5:-}
        sources_emit_error "$_sc_fail_code" "$_sc_fail_msg" "$_sc_fail_http" "$_sc_fail_retry" "$_sc_fail_detail"
        [ -z "${_sc_used:-}" ] || rm -f "$_sc_used" 2>/dev/null || :
        [ -z "${_sc_dir:-}" ] || rm -rf "$_sc_dir" 2>/dev/null || :
        sources_lock_release
        return 1
    }
    _sc_tok_file="$SOURCES_TOKEN_DIR/$_sc_token.json"
    if [ ! -f "$_sc_tok_file" ] || [ -L "$_sc_tok_file" ]; then
        _sc_fail invalid_token 'Preview token is invalid or already used.' '' '' 'Unknown or consumed preview token.'
        return 1
    fi
    _sc_used="$SOURCES_TOKEN_DIR/.used.$$.$_sc_token"
    mv -f "$_sc_tok_file" "$_sc_used" 2>/dev/null || {
        _sc_fail invalid_token 'Preview token is invalid or already used.' '' '' 'Could not consume preview token.'
        return 1
    }
    if ! "$JQ" -se 'length == 1 and (.[0] | type == "object")' "$_sc_used" >/dev/null 2>&1; then
        _sc_fail invalid_token 'Preview token is invalid.' '' '' 'Malformed preview token record.'
        return 1
    fi
    _sc_token_url=$("$JQ" -r '.url // ""' "$_sc_used")
    _sc_token_input=$("$JQ" -r '.input // ""' "$_sc_used")
    _sc_source_id=$("$JQ" -r '.source_id // ""' "$_sc_used")
    _sc_name=$("$JQ" -r '.name // ""' "$_sc_used")
    _sc_count=$("$JQ" -r '.count // 0' "$_sc_used")
    _sc_verified=$("$JQ" -r 'if .verified == true then "true" else "false" end' "$_sc_used")
    _sc_token_fp=$("$JQ" -r '.fingerprint // ""' "$_sc_used")
    _sc_catalog_sha=$("$JQ" -r '.catalog_sha256 // ""' "$_sc_used")
    _sc_created=$("$JQ" -r '.created // 0' "$_sc_used")
    _sc_expires=$("$JQ" -r '.expires // 0' "$_sc_used")
    _sc_ttl=$("$JQ" -r '.ttl // 300' "$_sc_used")
    _sc_pin_state=$("$JQ" -r '.pin_state // ""' "$_sc_used")
    _sc_pin_fp=$("$JQ" -r '.pin_fingerprint // ""' "$_sc_used")
    _sc_installed_digest=$("$JQ" -r '.installed_digest // ""' "$_sc_used")
    _sc_boot=$("$JQ" -r '.boot_id // ""' "$_sc_used")
    _sc_existing=$("$JQ" -r 'if .existing == true then "true" else "false" end' "$_sc_used")
    case $_sc_created in ''|*[!0-9]*) _sc_created=0 ;; esac
    case $_sc_expires in ''|*[!0-9]*) _sc_expires=0 ;; esac
    _sc_now=$(sources_now_epoch)
    case $_sc_now in ''|*[!0-9]*) _sc_now=0 ;; esac
    case $_sc_ttl in ''|*[!0-9]*) _sc_ttl=300 ;; esac
    if [ "$_sc_now" -ge "$_sc_expires" ] 2>/dev/null ||
        [ "$((_sc_now - _sc_created))" -ge "$_sc_ttl" ] 2>/dev/null; then
        _sc_fail expired_token 'Preview token has expired.' '' '' 'Preview tokens expire after five minutes; preview again.'
        return 1
    fi
    if [ "$_sc_token_url" != "$_sc_url" ]; then
        _sc_fail stale_preview 'URL does not match the preview.' '' '' 'Preview token is bound to a different source URL.'
        return 1
    fi
    _sc_boot_now=$(sources_boot_id)
    if [ "$_sc_boot_now" != "$_sc_boot" ]; then
        _sc_fail stale_preview 'Device boot changed since preview.' '' '' 'Preview token is bound to another boot.'
        return 1
    fi
    _sc_installed_now=$(sources_state_digest) || _sc_installed_now='unknown'
    if [ "$_sc_installed_now" != "$_sc_installed_digest" ]; then
        _sc_fail stale_preview 'Installed state or sources changed since preview.' '' '' 'Preview token is stale; preview again.'
        return 1
    fi
    _sc_pin_state_now=$(sources_pin_state "$_sc_source_id")
    if [ "$_sc_pin_state_now" != "$_sc_pin_state" ]; then
        _sc_fail stale_preview 'Pinned key state changed since preview.' '' '' 'Preview token is bound to another pin state.'
        return 1
    fi
    # Validate supplied fingerprint against preview.
    if [ "$_sc_verified" = true ]; then
        if ! sources_valid_fingerprint "$_sc_fp" || [ "$_sc_fp" != "$_sc_token_fp" ]; then
            _sc_fail fingerprint_mismatch 'Fingerprint does not match the previewed publisher key.' '' '' 'Explicit approval fingerprint mismatch.'
            return 1
        fi
    else
        case $_sc_fp in
            ''|-|null) ;;
            *)
                _sc_fail fingerprint_mismatch 'Unsigned feed has no fingerprint to approve.' '' '' 'Fingerprint supplied for an unsigned preview.'
                return 1 ;;
        esac
        if [ -n "$_sc_token_fp" ]; then
            _sc_fail stale_preview 'Preview signature state is inconsistent.' '' '' 'Unexpected fingerprint on unsigned preview.'
            return 1
        fi
    fi
    # Recheck duplicate and ID under lock.
    _sc_existing_name=''
    _sc_existing_enabled=false
    if [ "$_sc_existing" = true ]; then
        _sc_existing_ok=false
        if [ "$_sc_source_id" != official ] && [ "$_sc_source_id" != nactopus ] && [ -r "$SOURCES_FILE" ]; then
            _sc_existing_rec=$("$JQ" -c --arg id "$_sc_source_id" '
                [(.sources // [])[]? | select(type == "object" and .id == $id)][0] // empty
            ' "$SOURCES_FILE" 2>/dev/null || :)
            _sc_existing_url=''
            if [ -n "$_sc_existing_rec" ]; then
                _sc_existing_url=$(printf '%s' "$_sc_existing_rec" | "$JQ" -r '.url // ""' 2>/dev/null || :)
            fi
            if [ "$_sc_existing_url" = "$_sc_url" ]; then
                sources_record_policy "$_sc_source_id"
                if [ "$_SRP_OFFICIAL" = false ] && [ "$_SRP_SPOOF_OFFICIAL" != true ] &&
                    [ "$_SRP_CANONICAL" = true ] && [ "$_SRP_AUTHORIZED_UNSIGNED" != true ] &&
                    [ -z "$_SRP_PINNED_KEY" ]; then
                    _sc_existing_name=$(printf '%s' "$_sc_existing_rec" | "$JQ" -r '.name // ""' 2>/dev/null || :)
                    _sc_existing_enabled=$(printf '%s' "$_sc_existing_rec" | "$JQ" -r 'if .enabled == true then "true" else "false" end' 2>/dev/null || printf 'false')
                    _sc_existing_ok=true
                fi
            fi
        fi
        [ "$_sc_existing_ok" = true ] || {
            _sc_fail stale_preview 'Source changed since preview.' '' '' 'Existing source is no longer eligible for unsigned reapproval.'
            return 1
        }
    else
        if sources_duplicate_url "$_sc_url"; then
            _sc_fail invalid_input 'Source is already configured.' '' '' 'Duplicate source URL.'
            return 1
        fi
        _sc_derived=$(derive_source_id "$_sc_url") || {
            _sc_fail invalid_input 'Cannot derive a source ID.' '' '' 'Cannot derive source ID.'
            return 1
        }
        if [ "$_sc_derived" != "$_sc_source_id" ]; then
            _sc_fail stale_preview 'Source identity changed since preview.' '' '' 'Preview token source ID changed.'
            return 1
        fi
    fi
    _sc_dir=$(sources_tmp_path confirm)
    if ! sources_fetch_bundle preview "$_sc_source_id" "$_sc_url" "$_sc_dir"; then
        _sc_fail "$_BUNDLE_CODE" "$_BUNDLE_MSG" "$_BUNDLE_HTTP" "$_BUNDLE_RETRY_AFTER" "$_BUNDLE_DETAIL"
        return 1
    fi
    if [ "$_BUNDLE_VERIFIED" != "$_sc_verified" ]; then
        _sc_fail stale_preview 'Signature verification state changed since preview.' '' '' 'Source signature state changed.'
        return 1
    fi
    if [ "$_BUNDLE_CATALOG_SHA" != "$_sc_catalog_sha" ]; then
        _sc_fail stale_preview 'Source catalog changed since preview.' '' '' 'Source catalog bytes differ from preview.'
        return 1
    fi
    if [ "$_sc_verified" = true ] && [ "$_BUNDLE_FINGERPRINT" != "$_sc_token_fp" ]; then
        _sc_fail key_changed 'Publisher key changed since preview.' '' '' 'Previewed and confirmed publisher key differ.'
        return 1
    fi
    if ! sources_index_ok "$_sc_dir/catalog.json"; then
        _sc_detail='Catalog is not a valid Nactopus v1 catalog.'
        _sc_msg=$(sources_error_message invalid_catalog "$_BUNDLE_HTTP" "$_sc_detail" "$_sc_url")
        _sc_fail invalid_catalog "$_sc_msg" "$_BUNDLE_HTTP" '' "$_sc_detail"
        return 1
    fi
    _sc_builtin_official=false
    if [ "$_sc_source_id" = official ] && [ "$_sc_url" = "$SOURCES_OFFICIAL_DEMO_URL" ]; then
        _sc_builtin_official=true
    fi
    _sc_spoof_official=false
    if [ "$_sc_source_id" = official ] && [ "$_sc_builtin_official" != true ]; then
        _sc_spoof_official=true
    fi
    _sc_trusted_unsigned=false
    _sc_install_allowed=false
    if [ "$_sc_verified" = true ]; then
        _sc_install_allowed=true
    else
        if [ "$_sc_builtin_official" = true ]; then
            _sc_trusted_unsigned=true
        elif [ "$_sc_spoof_official" != true ]; then
            if [ "$_sc_env_approve" = "1" ]; then
                _sc_trusted_unsigned=true
            elif "$JQ" -e --arg u "$_sc_url" '
                (.unsigned_approvals | type) == "object" and .unsigned_approvals[$u] == true
            ' "$SOURCES_FILE" >/dev/null 2>&1; then
                _sc_trusted_unsigned=true
            fi
        fi
        [ "$_sc_trusted_unsigned" = true ] && _sc_install_allowed=true
    fi
    if [ "$_sc_existing" = true ] && [ "$_sc_verified" != true ] &&
        [ "$_sc_trusted_unsigned" != true ]; then
        _sc_fail unsigned 'Unsigned approval is required for this source.' '' '' 'Set NACTOPUS_APPROVE_UNSIGNED=1 to approve unsigned installation.'
        return 1
    fi
    if [ "$_sc_existing" = true ] && [ "$_sc_existing_enabled" != true ]; then
        _sc_install_allowed=false
    fi
    # Verify current pin consistency (key rotation requires deliberate re-enrollment).
    _sc_current_key=$(source_key_file "$_sc_source_id")
    _sc_current_pin_fp=''
    if [ -n "$_sc_current_key" ]; then
        _sc_current_pin_fp=$(sources_pem_fingerprint "$_sc_current_key" 2>/dev/null || :)
        if [ -z "$_sc_current_pin_fp" ]; then
            _sc_fail bad_signature 'Pinned public key is invalid.' '' '' 'Invalid pinned key.'
            return 1
        fi
        if [ "$_sc_verified" != true ]; then
            _sc_fail unsigned 'Pinned publisher key requires a valid catalog signature.' '' '' 'Unsigned source cannot bypass a pinned key.'
            return 1
        fi
        if [ "$_sc_current_pin_fp" != "$_sc_token_fp" ]; then
            _sc_fail key_changed 'Pinned publisher key differs from the approved key.' '' '' 'Key change rejected until deliberate re-enrollment.'
            return 1
        fi
    fi
    # Commit pin atomically if verified and not already present.
    _sc_pin_created=''
    if [ "$_sc_verified" = true ]; then
        mkdir -p "$ROOT/etc/keys" || { _sc_fail offline 'Cannot create keys directory.' '' '' 'Cannot create keys directory.'; return 1; }
        [ ! -L "$ROOT/etc/keys" ] || { _sc_fail key_changed 'Unsafe keys directory.' '' '' 'Keys directory is a symlink.'; return 1; }
        _sc_pin_dst="$ROOT/etc/keys/$_sc_source_id.pub"
        if [ ! -e "$_sc_pin_dst" ]; then
            _sc_pin_tmp="$ROOT/etc/keys/.$_sc_source_id.pub.$$.tmp"
            _sc_remote_pub=$_BUNDLE_REMOTE_PUB
            if [ -z "$_sc_remote_pub" ] || [ ! -f "$_sc_remote_pub" ]; then
                _sc_fail key_changed 'Publisher public key is unavailable for pinning.' '' '' 'Cannot pin publisher key.'
                return 1
            fi
            if ! cp "$_sc_remote_pub" "$_sc_pin_tmp" 2>/dev/null; then
                _sc_fail offline 'Cannot stage public key.' '' '' 'Cannot write public key.'
                return 1
            fi
            chmod 600 "$_sc_pin_tmp" 2>/dev/null || :
            chmod 644 "$_sc_pin_tmp" 2>/dev/null || :
            if ! mv -f "$_sc_pin_tmp" "$_sc_pin_dst"; then
                rm -f "$_sc_pin_tmp"
                _sc_fail offline 'Cannot save public key.' '' '' 'Cannot install public key atomically.'
                return 1
            fi
            _sc_pin_created=$_sc_pin_dst
        fi
    fi
    _sc_old_sources=$(sources_tmp_path sources_backup)
    cp "$SOURCES_FILE" "$_sc_old_sources" 2>/dev/null || {
        [ -z "$_sc_pin_created" ] || rm -f "$_sc_pin_created"
        _sc_fail offline 'Cannot back up sources file.' '' '' 'Cannot back up sources file.'
        return 1
    }
    _sc_identity=$(sources_identity "$_sc_url")
    _sc_new_sources="$SOURCES_FILE.$$.new"
    if ! "$JQ" --arg id "$_sc_source_id" --arg name "$_sc_name" --arg url "$_sc_url" \
        --arg ident "$_sc_identity" --argjson trusted "$_sc_trusted_unsigned" \
        --argjson existing "$_sc_existing" '
        (if $existing then
            .sources = [.sources[] | if type == "object" and .id == $id then
                ((. + (if $trusted then {trusted_unsigned:true,trusted_unsigned_url:$url} else {} end)) | del(.verified))
            else . end]
         else
            .sources += [({id:$id,name:$name,url:$url,official:false,enabled:true} +
                (if $trusted then {trusted_unsigned:true,trusted_unsigned_url:$url} else {} end))]
         end) |
        .bindings = ((if (.bindings | type) == "object" then .bindings else {} end) + {($id): $ident}) |
        (if $trusted then
            .unsigned_approvals = ((if (.unsigned_approvals | type) == "object" then .unsigned_approvals else {} end) + {($url): true})
         else . end)
    ' "$SOURCES_FILE" > "$_sc_new_sources" 2>/dev/null; then
        rm -f "$_sc_new_sources" "$_sc_old_sources"
        [ -z "$_sc_pin_created" ] || rm -f "$_sc_pin_created"
        _sc_fail offline 'Cannot update sources file.' '' '' 'Cannot serialize sources record.'
        return 1
    fi
    chmod 644 "$_sc_new_sources" 2>/dev/null || :
    _sc_cache_tmp="$SOURCES_CACHE/.$_sc_source_id.json.$$.tmp"
    if ! cp "$_sc_dir/catalog.json" "$_sc_cache_tmp" 2>/dev/null; then
        rm -f "$_sc_new_sources" "$_sc_old_sources" "$_sc_cache_tmp"
        [ -z "$_sc_pin_created" ] || rm -f "$_sc_pin_created"
        _sc_fail offline 'Cannot stage source cache.' '' '' 'Cannot stage source cache.'
        return 1
    fi
    chmod 644 "$_sc_cache_tmp" 2>/dev/null || :
    if ! mv -f "$_sc_new_sources" "$SOURCES_FILE"; then
        if [ -r "$_sc_old_sources" ]; then
            cp "$_sc_old_sources" "$SOURCES_FILE.$$.restore" 2>/dev/null &&
                mv -f "$SOURCES_FILE.$$.restore" "$SOURCES_FILE" 2>/dev/null || :
        fi
        rm -f "$_sc_new_sources" "$_sc_cache_tmp"
        [ -z "$_sc_pin_created" ] || rm -f "$_sc_pin_created"
        _sc_fail offline 'Cannot save source record.' '' '' 'Cannot atomically save sources file.'
        return 1
    fi
    if ! mv -f "$_sc_cache_tmp" "$SOURCES_CACHE/$_sc_source_id.json"; then
        if [ -r "$_sc_old_sources" ]; then
            cp "$_sc_old_sources" "$SOURCES_FILE.$$.restore" 2>/dev/null &&
                mv -f "$SOURCES_FILE.$$.restore" "$SOURCES_FILE" 2>/dev/null || :
        fi
        rm -f "$_sc_cache_tmp"
        [ -z "$_sc_pin_created" ] || rm -f "$_sc_pin_created"
        _sc_fail offline 'Cannot save source cache.' '' '' 'Cannot atomically replace source cache.'
        return 1
    fi
    rm -f "$_sc_old_sources"
    sources_status_success "$_sc_source_id" "$_sc_verified" "$_sc_token_fp" "$_sc_catalog_sha" || :
    # Rebuild merged catalog; failure here should not lose the new source.
    if [ -n "${SOURCES_MAIN_IN_STANDALONE:-}" ]; then
        rebuild_merged_cache >/dev/null 2>&1 || :
    else
        rebuild_merged_cache >/dev/null 2>&1 || :
    fi
    printf 'true' > "$RUN/online" 2>/dev/null || :
    _sc_fp_json=null
    sources_valid_fingerprint "$_sc_token_fp" && _sc_fp_json="\"$_sc_token_fp\""
    _sc_out_name=$_sc_name
    if [ "$_sc_existing" = true ] && [ -n "$_sc_existing_name" ]; then
        _sc_out_name=$_sc_existing_name
    fi
    _sc_data=$("$JQ" -cn \
        --arg id "$_sc_source_id" \
        --arg url "$_sc_url" \
        --arg name "$_sc_out_name" \
        --argjson verified "$_sc_verified" \
        --argjson fingerprint "$_sc_fp_json" \
        --argjson count "$_sc_count" \
        --argjson trusted_unsigned "$_sc_trusted_unsigned" \
        --argjson install_allowed "$_sc_install_allowed" \
        --argjson reapproved "$_sc_existing" \
        '{source_id:$id,url:$url,name:$name,count:$count,fingerprint:$fingerprint,verified:$verified,trusted_unsigned:$trusted_unsigned,install_allowed:$install_allowed,reapproved:$reapproved}')
    rm -f "$_sc_used"
    rm -rf "$_sc_dir"
    sources_lock_release
    sources_emit_result true ok 'Source added.' "$_sc_data"
}

# Legacy CLI handler: source-add URL [NAME].
source_add() {
    if [ $# -lt 1 ] || [ $# -gt 2 ]; then
        printf '%s\n' 'Usage: source-add <url> [name]' >&2
        return 1
    fi
    _sa_url_arg=$1
    _sa_name_arg=${2:-}
    if [ -n "$_sa_name_arg" ]; then
        # Preview with the explicit display name so the confirmation binds it.
        if _sa_prev=$(sources_preview_impl "$_sa_url_arg" "$_sa_name_arg"); then _sa_prc=0; else _sa_prc=$?; fi
    else
        if _sa_prev=$(source_preview "$_sa_url_arg"); then _sa_prc=0; else _sa_prc=$?; fi
    fi
    if [ "$_sa_prc" -ne 0 ]; then
        _sa_msg=$(printf '%s' "$_sa_prev" | "$JQ" -r '.message // "Source preview failed."' 2>/dev/null || printf 'Source preview failed.')
        printf '%s\n' "$_sa_msg" >&2
        return 1
    fi
    _sa_ok=$(printf '%s' "$_sa_prev" | "$JQ" -r '.ok // false' 2>/dev/null || printf 'false')
    if [ "$_sa_ok" != true ]; then
        printf '%s\n' "$(printf '%s' "$_sa_prev" | "$JQ" -r '.message // "Source preview failed."' 2>/dev/null)" >&2
        return 1
    fi
    _sa_token=$(printf '%s' "$_sa_prev" | "$JQ" -r '.data.preview_token // ""')
    _sa_fp=$(printf '%s' "$_sa_prev" | "$JQ" -r '.data.fingerprint // ""')
    _sa_url=$(printf '%s' "$_sa_prev" | "$JQ" -r '.data.url // ""')
    _sa_name=$(printf '%s' "$_sa_prev" | "$JQ" -r '.data.name // ""')
    # Legacy source-add is never an unsigned approval path, even if the caller
    # environment happens to carry NACTOPUS_APPROVE_UNSIGNED=1. A URL that was
    # previously explicitly approved still retains that one-time approval.
    if _sa_conf=$(sources_confirm_impl "$_sa_url_arg" "$_sa_token" "$_sa_fp" 0); then _sa_crc=0; else _sa_crc=$?; fi
    if [ "$_sa_crc" -ne 0 ]; then
        _sa_msg=$(printf '%s' "$_sa_conf" | "$JQ" -r '.message // "Source confirmation failed."' 2>/dev/null || printf 'Source confirmation failed.')
        printf '%s\n' "$_sa_msg" >&2
        return 1
    fi
    _sa_sid=$(printf '%s' "$_sa_conf" | "$JQ" -r '.data.source_id // ""')
    _sa_out_name=$(printf '%s' "$_sa_conf" | "$JQ" -r '.data.name // ""')
    # Explicit legacy name override was already bound into preview/confirm.
    [ -n "$_sa_name_arg" ] && _sa_out_name=$_sa_name_arg
    _sa_out_url=$(printf '%s' "$_sa_conf" | "$JQ" -r '.data.url // ""')
    _sa_verified=$(printf '%s' "$_sa_conf" | "$JQ" -r '.data.verified // false')
    _sa_trusted_unsigned=$(printf '%s' "$_sa_conf" | "$JQ" -r '.data.trusted_unsigned // false')
    _sa_install_allowed=$(printf '%s' "$_sa_conf" | "$JQ" -r '.data.install_allowed // false')
    _sa_reapproved=$(printf '%s' "$_sa_conf" | "$JQ" -r '.data.reapproved // false')
    "$JQ" -n --arg id "$_sa_sid" --arg name "$_sa_out_name" --arg url "$_sa_out_url" \
        --argjson verified "$_sa_verified" --argjson trusted_unsigned "$_sa_trusted_unsigned" \
        --argjson install_allowed "$_sa_install_allowed" --argjson reapproved "$_sa_reapproved" \
        '{ok:true,source_id:$id,name:$name,url:$url,verified:$verified,trusted_unsigned:$trusted_unsigned,install_allowed:$install_allowed,reapproved:$reapproved}'
}

source_add_legacy() {
    source_add "$@"
}

# ---------------------------------------------------------------------------
# Sync
# ---------------------------------------------------------------------------

sources_self_update_key() {
    for _ssuk_file in "$ROOT/etc/self-update.pub" "$ROOT/etc/keys/nactopus.pub" "$ROOT/etc/publisher.pub"; do
        if [ -f "$_ssuk_file" ] && [ ! -L "$_ssuk_file" ] && [ -r "$_ssuk_file" ]; then
            printf '%s' "$_ssuk_file"
            return 0
        fi
    done
    return 0
}

sources_self_update_manifest_ok() {
    _ssumo_file=$1
    sources_require_jq || return 1
    [ -f "$_ssumo_file" ] && [ ! -L "$_ssumo_file" ] && [ -r "$_ssumo_file" ] || return 1
    "$JQ" -se '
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
        )' "$_ssumo_file" >/dev/null 2>&1
}

# Fetch and validate the built-in Nactopus self-update manifest. This is not a
# package catalog and must never be parsed or cached as index.json. Sets
# _SSU_CODE/_SSU_HTTP/_SSU_RETRY_AFTER/_SSU_DETAIL/_SSU_SHA plus
# _SSU_VERIFIED/_SSU_FINGERPRINT, which record whether OpenSSL verification
# actually ran and the fingerprint of the pinned key that verified. Without a
# provisioned pin the fetch still syncs for display but records verified=false;
# manager self-update itself fails closed in nactopus-pkg.sh.
sources_sync_self_update() {
    _ssu_id=$1 _ssu_url=$2
    _SSU_CODE='' _SSU_HTTP='' _SSU_RETRY_AFTER='' _SSU_DETAIL='' _SSU_SHA=''
    _SSU_VERIFIED=false _SSU_FINGERPRINT=''
    _ssu_dir=$(sources_tmp_path self_update)
    rm -rf "$_ssu_dir"
    mkdir -p "$_ssu_dir" 2>/dev/null || {
        _SSU_CODE=offline
        _SSU_DETAIL='Cannot create self-update staging directory.'
        return 1
    }
    chmod 700 "$_ssu_dir" 2>/dev/null || :
    _ssu_max=${NACTOPUS_SOURCE_MAX_BYTES:-1048576}
    case $_ssu_max in ''|*[!0-9]*|0) _ssu_max=1048576 ;; esac
    _ssu_timeout=${NACTOPUS_SOURCE_TIMEOUT:-30}
    case $_ssu_timeout in ''|*[!0-9]*|0) _ssu_timeout=30 ;; esac
    _ssu_file="$_ssu_dir/self-update.json"
    if ! sources_fetch_once "$_ssu_url" "$_ssu_file" "$_ssu_max" "$_ssu_timeout"; then
        _SSU_CODE=$_SF_CODE
        _SSU_HTTP=$_SF_HTTP
        _SSU_RETRY_AFTER=$_SF_RETRY_AFTER
        _SSU_DETAIL=$_SF_DETAIL
        sources_cleanup_dir "$_ssu_dir"
        return 1
    fi
    _SSU_HTTP=$_SF_HTTP
    if ! sources_self_update_manifest_ok "$_ssu_file"; then
        _SSU_CODE=invalid_catalog
        _SSU_DETAIL='Invalid self-update manifest.'
        sources_cleanup_dir "$_ssu_dir"
        return 1
    fi
    _ssu_key=$(sources_self_update_key)
    if [ -n "$_ssu_key" ]; then
        if ! sources_fetch_once "${_ssu_url}.sig" "$_ssu_dir/self-update.json.sig" "$_ssu_max" "$_ssu_timeout"; then
            _SSU_CODE=unsigned
            _SSU_HTTP=$_SF_HTTP
            _SSU_DETAIL='Self-update manifest signature is missing or unavailable.'
            sources_cleanup_dir "$_ssu_dir"
            return 1
        fi
        if ! sources_verify_sig "$_ssu_key" "$_ssu_dir/self-update.json.sig" "$_ssu_file"; then
            _SSU_CODE=bad_signature
            _SSU_HTTP=$_SF_HTTP
            _SSU_DETAIL='Self-update manifest signature verification failed.'
            sources_cleanup_dir "$_ssu_dir"
            return 1
        fi
        _SSU_FINGERPRINT=$(sources_pem_fingerprint "$_ssu_key" 2>/dev/null || :)
        if [ -z "$_SSU_FINGERPRINT" ]; then
            _SSU_CODE=bad_signature
            _SSU_HTTP=$_SF_HTTP
            _SSU_DETAIL='Pinned self-update public key is not a valid PEM public key.'
            sources_cleanup_dir "$_ssu_dir"
            return 1
        fi
        _SSU_VERIFIED=true
    fi
    _SSU_SHA=$(sources_sha256_file "$_ssu_file") || {
        _SSU_CODE=offline
        _SSU_DETAIL='Cannot hash downloaded self-update manifest.'
        sources_cleanup_dir "$_ssu_dir"
        return 1
    }
    sources_cleanup_dir "$_ssu_dir"
    return 0
}

# Sync one configured source. Sets _reason, _status, _error_code, _http_status,
# _retry_after and prints a sanitized diagnostic to stderr on failure.
sync_one_source() {
    _sos_id=$1 _sos_raw=$2
    ensure_sources_file || return 1
    _reason=''
    _status=''
    _error_code=''
    _http_status=''
    _retry_after=''
    _sos_url=''
    if normalize_source_url_legacy "$_sos_raw" >/dev/null 2>&1 &&
        _sos_legacy_url=$(normalize_source_url_legacy "$_sos_raw"); then
        # Use the legacy raw form only when the stored record literally is the
        # old bare GitHub shorthand; otherwise preserve the stored URL.
        _sos_trim=$(printf '%s' "$_sos_raw" | sed 's/^[ 	]*//; s/[ 	]*$//')
        case $_sos_trim in
            https://github.com/?*)
                _sos_rest=${_sos_trim#https://github.com/}
                _sos_rest=${_sos_rest%/}
                case $_sos_rest in
                    */*)
                        _sos_after=${_sos_rest#*/}
                        case $_sos_after in
                            */*|'') ;;
                            *) _sos_url=$_sos_legacy_url ;;
                        esac ;;
                esac ;;
        esac
    fi
    if [ -z "$_sos_url" ]; then
        if ! normalize_source_url "$_sos_raw" >/dev/null 2>&1; then
            _error_code=invalid_input
            _reason='Invalid HTTPS source URL.'
            _status=error
            _SOURCES_FAIL_DETAIL=${_SOURCES_NORM_ERROR:-Invalid source URL.}
            _http_status=''
            printf '%s: invalid_input: %s\n' "$_sos_id" "$_SOURCES_FAIL_DETAIL" >&2
            return 1
        fi
        _sos_url=$(normalize_source_url "$_sos_raw")
    fi
    _sos_kind=$("$JQ" -r --arg id "$_sos_id" '
        [(.sources // [])[]? | select(type == "object" and .id == $id)][0].kind // ""
    ' "$SOURCES_FILE" 2>/dev/null || :)
    if [ "$_sos_kind" = self_update ]; then
        if sources_sync_self_update "$_sos_id" "$_sos_url"; then
            sources_status_success "$_sos_id" "$_SSU_VERIFIED" "$_SSU_FINGERPRINT" "$_SSU_SHA" || :
            _status=synced
            _reason=''
            _error_code=''
            _http_status=''
            _retry_after=''
            return 0
        fi
        _error_code=$_SSU_CODE
        _http_status=$_SSU_HTTP
        _retry_after=$_SSU_RETRY_AFTER
        _SOURCES_FAIL_DETAIL=$_SSU_DETAIL
        _sem_retry=$_SSU_RETRY_AFTER
        _sos_msg=$(sources_error_message "$_error_code" "$_http_status" "$_SSU_DETAIL" "$_sos_url")
        _status=error
        sources_status_failure "$_sos_id" "$_sos_msg" "$_error_code" "$_http_status" "$_retry_after" false || :
        case $_error_code in
            invalid_catalog|unsigned|key_changed|bad_signature)
                _reason=$_sos_msg ;;
            *)
                _reason='Download failed.' ;;
        esac
        printf '%s: %s: %s\n' "$_sos_id" "$_error_code" "$_sos_msg" >&2
        return 1
    fi
    _sos_cache="$SOURCES_CACHE/$_sos_id.json"
    _sos_dir=$(sources_tmp_path sync)
    if ! sources_fetch_bundle sync "$_sos_id" "$_sos_url" "$_sos_dir"; then
        _error_code=$_BUNDLE_CODE
        _http_status=$_BUNDLE_HTTP
        _retry_after=$_BUNDLE_RETRY_AFTER
        _SOURCES_FAIL_DETAIL=$_BUNDLE_DETAIL
        _sos_msg=$_BUNDLE_MSG
        sources_cleanup_dir "$_sos_dir"
        _sos_stale=false
        sources_index_ok "$_sos_cache" && _sos_stale=true
        if [ "$_sos_stale" = true ]; then
            _status=stale
        else
            _status=error
        fi
        sources_status_failure "$_sos_id" "$_sos_msg" "$_error_code" "$_http_status" "$_retry_after" "$_sos_stale" || :
        _reason=$_sos_msg
        case $_error_code in
            invalid_catalog|unsigned|key_changed|bad_signature)
                _reason=$_sos_msg ;;
            *)
                _reason='Download failed.' ;;
        esac
        printf '%s: %s: %s\n' "$_sos_id" "$_error_code" "$_sos_msg" >&2
        return 1
    fi
    if ! sources_index_ok "$_sos_dir/catalog.json"; then
        _detail='Catalog is not a valid Nactopus v1 catalog.'
        _msg=$(sources_error_message invalid_catalog "$_BUNDLE_HTTP" "$_detail" "$_sos_url")
        sources_cleanup_dir "$_sos_dir"
        _error_code=invalid_catalog
        _http_status=$_BUNDLE_HTTP
        _SOURCES_FAIL_DETAIL=$_detail
        _sos_stale=false
        sources_index_ok "$_sos_cache" && _sos_stale=true
        if [ "$_sos_stale" = true ]; then _status=stale; else _status=error; fi
        sources_status_failure "$_sos_id" "$_msg" "$_error_code" "$_http_status" '' "$_sos_stale" || :
        _reason=$_msg
        printf '%s: %s: %s\n' "$_sos_id" "$_error_code" "$_msg" >&2
        return 1
    fi
    _sos_cache_tmp="$SOURCES_CACHE/.$_sos_id.json.$$.tmp"
    if ! cp "$_sos_dir/catalog.json" "$_sos_cache_tmp" 2>/dev/null ||
        ! chmod 644 "$_sos_cache_tmp" 2>/dev/null ||
        ! mv -f "$_sos_cache_tmp" "$_sos_cache" 2>/dev/null; then
        rm -f "$_sos_cache_tmp"
        sources_cleanup_dir "$_sos_dir"
        _error_code=offline
        _reason='Cannot save index.'
        _status=error
        _SOURCES_FAIL_DETAIL='Cannot atomically replace source cache.'
        sources_status_failure "$_sos_id" "$_reason" "$_error_code" '' '' false || :
        printf '%s: %s: %s\n' "$_sos_id" "$_error_code" "$_reason" >&2
        return 1
    fi
    sources_cleanup_dir "$_sos_dir"
    sources_status_success "$_sos_id" "$_BUNDLE_VERIFIED" "$_BUNDLE_FINGERPRINT" "$_BUNDLE_CATALOG_SHA" || :
    _status=synced
    _reason=''
    _error_code=''
    _http_status=''
    _retry_after=''
    return 0
}

verify_index_sig() {
    _vis_id=$1 _vis_file=$2 _vis_url=$3
    _vis_key=$(source_key_file "$_vis_id")
    if [ -z "$_vis_key" ]; then
        # No pinned key: an unsigned feed remains browse-only; a signed feed
        # with a key present is handled by fetch_bundle.
        return 0
    fi
    _vis_sig="${_vis_file}.sig"
    if ! sources_fetch_once "${_vis_url}.sig" "$_vis_sig" 1048576 30; then
        rm -f "$_vis_sig"
        return 1
    fi
    _vis_ok=1
    sources_verify_sig "$_vis_key" "$_vis_sig" "$_vis_file" || _vis_ok=0
    rm -f "$_vis_sig"
    return $_vis_ok
}

# ---------------------------------------------------------------------------
# Source rows / catalog package rows / merged cache
# ---------------------------------------------------------------------------

enabled_ids() {
    _eids_n=$("$JQ" -r '.sources | length' "$SOURCES_FILE" 2>/dev/null || printf '0')
    _eids_i=0
    # Official first, then configured order, matching old behavior.
    _eids_tmp1=$(sources_tmp_path enabled_official)
    _eids_tmp2=$(sources_tmp_path enabled_other)
    : > "$_eids_tmp1"; : > "$_eids_tmp2"
    while [ "$_eids_i" -lt "$_eids_n" ]; do
        _eids_row=$("$JQ" -r --argjson i "$_eids_i" '.sources[$i] | select(.enabled == true) | "\(.official)\t\(.id)"' "$SOURCES_FILE" 2>/dev/null || :)
        [ -n "$_eids_row" ] || { _eids_i=$((_eids_i + 1)); continue; }
        _eids_off=${_eids_row%%	*}
        _eids_id=${_eids_row#*	}
        if [ "$_eids_off" = true ]; then
            printf '%s\n' "$_eids_id" >> "$_eids_tmp1"
        else
            printf '%s\n' "$_eids_id" >> "$_eids_tmp2"
        fi
        _eids_i=$((_eids_i + 1))
    done
    cat "$_eids_tmp1" "$_eids_tmp2"
    rm -f "$_eids_tmp1" "$_eids_tmp2"
}

sources_status_get() {
    _ssg_id=$1 _ssg_field=$2
    if [ -r "$SOURCES_STATUS" ]; then
        "$JQ" -r --arg id "$_ssg_id" --arg f "$_ssg_field" '
            .[$id] as $s |
            if $s == null then empty
            else
                if $f == "status" then ($s.status // "never")
                elif $f == "verified" then (if $s.verified == true then "true" else "false" end)
                elif $f == "stale" then (if $s.stale == true then "true" else "false" end)
                elif $f == "error" then ($s.error // "")
                elif $f == "error_code" then ($s.error_code // "")
                elif $f == "http_status" then (if ($s.http_status | type) == "number" then ($s.http_status | tostring) else "" end)
                elif $f == "last_success" then ($s.last_success // "")
                elif $f == "last_attempt" then ($s.last_attempt // "")
                elif $f == "last_success_ts" then (if ($s.last_success_ts | type) == "number" then ($s.last_success_ts | tostring) else "0" end)
                elif $f == "fingerprint" then ($s.fingerprint // "")
                else empty end
            end' "$SOURCES_STATUS" 2>/dev/null
    fi
}

# Verification is derived from the last actual signature check and the
# currently pinned key, never a remote/static flag or official identity.
sources_status_verified_now() {
    _ssv_id=$1
    _ssv_st=$(sources_status_get "$_ssv_id" verified)
    [ "$_ssv_st" = true ] || return 0
    _ssv_fp=$(sources_status_get "$_ssv_id" fingerprint)
    sources_valid_fingerprint "$_ssv_fp" || return 0
    _ssv_key=$(source_key_file "$_ssv_id")
    if sources_is_builtin_nactopus "$_ssv_id"; then
        # The built-in manager source verifies against the self-update pin,
        # which may live at etc/self-update.pub or etc/publisher.pub.
        _ssv_key=$(sources_self_update_key)
    fi
    [ -n "$_ssv_key" ] || return 0
    _ssv_now_fp=$(sources_pem_fingerprint "$_ssv_key" 2>/dev/null || :)
    [ "$_ssv_now_fp" = "$_ssv_fp" ] || return 0
    printf 'true'
}

sources_is_builtin_nactopus() {
    _sibn_id=$1
    [ "$_sibn_id" = nactopus ] || return 1
    [ -r "$SOURCES_FILE" ] || return 1
    "$JQ" -e --arg id "$_sibn_id" --arg url "$SOURCES_NACTOPUS_URL" '
        any(.sources[]; type == "object" and .id == $id and .url == $url and
            .official == true and .kind == "self_update")
    ' "$SOURCES_FILE" >/dev/null 2>&1
}

# Is cached data fresh/usable for new installs and updates? Stale/error or
# disabled sources are excluded. Enabled unsigned browse-only feeds are fresh
# for display but separately gated by sources_cache_installable.
sources_cache_usable() {
    _scu_id=$1
    [ -f "$SOURCES_CACHE/$_scu_id.json" ] && [ ! -L "$SOURCES_CACHE/$_scu_id.json" ] || return 1
    sources_index_ok "$SOURCES_CACHE/$_scu_id.json" || return 1
    _scu_enabled=$("$JQ" -r --arg id "$_scu_id" '.sources[] | select(.id == $id) | if .enabled == true then "true" else "false" end' "$SOURCES_FILE" 2>/dev/null || printf 'false')
    [ "$_scu_enabled" = true ] || return 1
    _scu_status=$(sources_status_get "$_scu_id" status)
    [ "$_scu_status" = synced ] || return 1
    _scu_stale=$(sources_status_get "$_scu_id" stale)
    [ "$_scu_stale" != true ] || return 1
    return 0
}

sources_cache_displayable() {
    _scd_id=$1
    [ -f "$SOURCES_CACHE/$_scd_id.json" ] && [ ! -L "$SOURCES_CACHE/$_scd_id.json" ] || return 1
    sources_index_ok "$SOURCES_CACHE/$_scd_id.json" || return 1
    _scd_enabled=$("$JQ" -r --arg id "$_scd_id" '.sources[] | select(.id == $id) | if .enabled == true then "true" else "false" end' "$SOURCES_FILE" 2>/dev/null || printf 'false')
    [ "$_scd_enabled" = true ]
}

sources_cache_installable() {
    _sci_id=$1
    sources_cache_usable "$_sci_id" || return 1
    _sci_verified=$(sources_status_verified_now "$_sci_id")
    [ "$_sci_verified" = true ] && return 0
    _sci_code=$(sources_status_get "$_sci_id" error_code)
    sources_trust_policy "$_sci_id" false "$_sci_code"
    [ "$_SPOL_TRUSTED_UNSIGNED" = true ] && return 0
    return 1
}

# Internal: emit package objects (JSONL) for enabled sources with valid cached
# data. Stale/unsigned packages are included for browsing but explicitly marked
# so planner/install paths exclude them from new installs and updates.
sources_package_rows() {
    for _spr_sid in "$@"; do
        sources_cache_displayable "$_spr_sid" || continue
        _spr_cache=$SOURCES_CACHE/$_spr_sid.json
        _spr_verified=$(sources_status_verified_now "$_spr_sid")
        [ "$_spr_verified" = true ] || _spr_verified=false
        _spr_stale=$(sources_status_get "$_spr_sid" stale)
        _spr_status=$(sources_status_get "$_spr_sid" status)
        if [ "$_spr_stale" != true ] && [ "$_spr_status" != synced ]; then
            _spr_stale=true
        fi
        [ "$_spr_stale" = true ] || _spr_stale=false
        _spr_code=$(sources_status_get "$_spr_sid" error_code)
        _spr_key_changed=false
        [ "$_spr_code" = key_changed ] && _spr_key_changed=true
        sources_trust_policy "$_spr_sid" "$_spr_verified" "$_spr_code"
        _spr_trusted_unsigned=$_SPOL_TRUSTED_UNSIGNED
        _spr_install_allowed=false
        if [ "$_SPOL_INSTALL_AUTH" = true ] && [ "$_spr_stale" != true ] &&
            [ "$_spr_status" = synced ] && [ -z "$_spr_code" ]; then
            _spr_install_allowed=true
        fi
        _spr_browse=true; [ "$_SPOL_INSTALL_AUTH" = true ] && _spr_browse=false
        _spr_unsigned=true; [ "$_spr_verified" = true ] && _spr_unsigned=false
        _spr_sig_verified=false; [ "$_spr_verified" = true ] && _spr_sig_verified=true
        _spr_sig_status=unsigned
        if [ "$_spr_verified" = true ]; then
            _spr_sig_status=verified
        elif [ "$_spr_code" = bad_signature ] || [ "$_spr_code" = key_changed ]; then
            _spr_sig_status=invalid
        fi
        "$JQ" -c --arg id "$_spr_sid" --argjson ver "$_spr_verified" \
            --argjson stale "$_spr_stale" --argjson browse "$_spr_browse" \
            --argjson unsigned "$_spr_unsigned" --argjson keychg "$_spr_key_changed" \
            --argjson sigver "$_spr_sig_verified" --arg sigstatus "$_spr_sig_status" \
            --argjson trusted_unsigned "$_spr_trusted_unsigned" \
            --argjson install_allowed "$_spr_install_allowed" \
            --slurpfile cfg "$SOURCES_FILE" '
            ($cfg[0].sources[] | select(.id == $id)) as $s |
            .packages[] + {source_id:$id, source_name:$s.name,
                official:($s.official == true), verified:$ver,
                stale:$stale, browse_only:$browse, unsigned:$unsigned,
                key_changed:$keychg, signature_verified:$sigver,
                signature_status:$sigstatus,
                trusted_unsigned:$trusted_unsigned,
                install_allowed:$install_allowed}
        ' "$_spr_cache" || return 1
    done
}

# Public source_rows: JSON array of enriched configured source rows.
source_rows() {
    ensure_sources_file || return 1
    sources_require_jq || return 1
    _sr_rows=$(sources_tmp_path rows)
    _sr_caches=$(sources_tmp_path caches)
    : > "$_sr_rows" || return 1
    : > "$_sr_caches" || return 1
    _sr_n=$("$JQ" -r '.sources | length' "$SOURCES_FILE")
    _sr_i=0
    while [ "$_sr_i" -lt "$_sr_n" ]; do
        _sr_src=$("$JQ" -c --argjson i "$_sr_i" '.sources[$i]' "$SOURCES_FILE")
        _sr_id=$(printf '%s' "$_sr_src" | "$JQ" -r '.id')
        if [ $# -gt 0 ]; then
            _sr_want=false
            for _sr_arg in "$@"; do
                [ "$_sr_arg" = "$_sr_id" ] && _sr_want=true
            done
            [ "$_sr_want" = true ] || { _sr_i=$((_sr_i + 1)); continue; }
        fi
        _sr_desc=''
        _sr_count=0
        _sr_cache=$SOURCES_CACHE/$_sr_id.json
        if sources_index_ok "$_sr_cache"; then
            _sr_desc=$("$JQ" -r '.repo.description | if type == "string" then . else "" end' "$_sr_cache" 2>/dev/null || :)
            _sr_count=$("$JQ" -r '.packages | length' "$_sr_cache" 2>/dev/null || printf '0')
        fi
        local_enabled=$(printf '%s' "$_sr_src" | "$JQ" -r 'if .enabled == true then "true" else "false" end')
        local_official=$(printf '%s' "$_sr_src" | "$JQ" -r 'if .official == true then "true" else "false" end')
        local_featured=$(printf '%s' "$_sr_src" | "$JQ" -r 'if .featured == true then "true" else "false" end')
        local_bundled=$(printf '%s' "$_sr_src" | "$JQ" -r 'if .bundled == true then "true" else "false" end')
        local_name=$(printf '%s' "$_sr_src" | "$JQ" -r '.name // ""')
        local_url=$(printf '%s' "$_sr_src" | "$JQ" -r '.url // ""')
        local_kind=$(printf '%s' "$_sr_src" | "$JQ" -r '.kind // "catalog"')
        local_removable=$(printf '%s' "$_sr_src" | "$JQ" -r '
            if .id == "nactopus" then "false"
            elif .removable == false then "false"
            else "true" end')
        _sr_is_builtin_nactopus=false
        sources_is_builtin_nactopus "$_sr_id" && _sr_is_builtin_nactopus=true
        _sr_has_status=$("$JQ" -r --arg id "$_sr_id" 'if has($id) then "yes" else "no" end' "$SOURCES_STATUS" 2>/dev/null || printf 'no')
        _sr_verified=false
        _sr_stale=false
        _sr_status=never
        _sr_error=''
        _sr_code=''
        _sr_http=''
        _sr_last_success=''
        _sr_last_attempt=''
        _sr_last_success_ts=0
        _sr_fp=''
        if [ "$_sr_has_status" = yes ]; then
            _sr_verified=$(sources_status_verified_now "$_sr_id")
            [ "$_sr_verified" = true ] || _sr_verified=false
            _sr_stale=$(sources_status_get "$_sr_id" stale)
            [ "$_sr_stale" = true ] || _sr_stale=false
            _sr_status=$(sources_status_get "$_sr_id" status)
            _sr_error=$(sources_status_get "$_sr_id" error)
            _sr_code=$(sources_status_get "$_sr_id" error_code)
            _sr_http=$(sources_status_get "$_sr_id" http_status)
            _sr_last_success=$(sources_status_get "$_sr_id" last_success)
            _sr_last_attempt=$(sources_status_get "$_sr_id" last_attempt)
            _sr_last_success_ts=$(sources_status_get "$_sr_id" last_success_ts)
            _sr_fp=$(sources_status_get "$_sr_id" fingerprint)
            [ -n "$_sr_status" ] || _sr_status=never
        elif [ -f "$_sr_cache" ]; then
            # Cache without an actual verification status is not trusted.
            _sr_status=synced
        fi
        if [ "$local_enabled" != true ]; then
            _sr_status=disabled
        fi
        case $_sr_status in
            synced) [ "$local_enabled" = true ] || _sr_status=disabled ;;
            stale|error) ;;
            *) [ "$local_enabled" = true ] && _sr_status=never ;;
        esac
        # Any failure while a valid cache exists (or after cache restoration)
        # is presented as visibly stale last-good data.
        if [ "$local_enabled" = true ] && [ "$_sr_status" != synced ] && [ "$_sr_status" != never ] &&
            [ "$_sr_status" != disabled ] && [ -f "$_sr_cache" ] && sources_index_ok "$_sr_cache"; then
            _sr_status=stale
            _sr_stale=true
        fi
        # stale only meaningful when cached good data exists and enabled
        if [ "$local_enabled" != true ] || ! sources_index_ok "$_sr_cache"; then
            _sr_stale=false
        fi
        _sr_http_json=null
        case $_sr_http in ''|*[!0-9]*) ;; *) _sr_http_json=$_sr_http ;; esac
        _sr_code_json=null
        [ -z "$_sr_code" ] || _sr_code_json="\"$_sr_code\""
        _sr_fp_json=null
        sources_valid_fingerprint "$_sr_fp" && _sr_fp_json="\"$_sr_fp\""
        _sr_ls_json=null
        [ -z "$_sr_last_success" ] || _sr_ls_json="\"$_sr_last_success\""
        _sr_la_json=null
        [ -z "$_sr_last_attempt" ] || _sr_la_json="\"$_sr_last_attempt\""
        _sr_trusted_unsigned=false
        _sr_install_allowed=false
        if [ "$_sr_is_builtin_nactopus" = true ]; then
            # A failed signature check supersedes the last successful verification.
            case $_sr_code in bad_signature|unsigned|key_changed) _sr_verified=false ;; esac
            # Built-in manager source: official/non-removable self_update
            # identity is preserved, but verified, signature_status and
            # install_allowed derive only from an actual signed sync against
            # the provisioned pin. A no-pin HTTPS fetch stays synced for
            # display yet remains unverified and not install_allowed.
            if [ "$_sr_verified" = true ] && [ "$local_enabled" = true ] &&
                [ "$_sr_has_status" = yes ] && [ "$_sr_status" = synced ] &&
                [ "$_sr_stale" != true ] && [ -z "$_sr_code" ]; then
                _sr_install_allowed=true
            fi
            _sr_browse_only=false
            _sr_unsigned=true
            [ "$_sr_verified" = true ] && _sr_unsigned=false
            _sr_key_changed=false
            [ "$_sr_code" = key_changed ] && _sr_key_changed=true
            _sr_sig_verified=false
            [ "$_sr_verified" = true ] && _sr_sig_verified=true
            _sr_sig_status=unsigned
            if [ "$_sr_verified" = true ]; then
                _sr_sig_status=verified
            elif [ "$_sr_code" = bad_signature ] || [ "$_sr_code" = key_changed ]; then
                _sr_sig_status=invalid
            fi
        else
            sources_trust_policy "$_sr_id" "$_sr_verified" "$_sr_code"
            _sr_trusted_unsigned=$_SPOL_TRUSTED_UNSIGNED
            if [ "$_SPOL_INSTALL_AUTH" = true ] && [ "$local_enabled" = true ] &&
                [ "$_sr_has_status" = yes ] && [ "$_sr_status" = synced ] &&
                [ "$_sr_stale" != true ] && [ -z "$_sr_code" ]; then
                _sr_install_allowed=true
            fi
            _sr_browse_only=true
            [ "$_SPOL_INSTALL_AUTH" = true ] && _sr_browse_only=false
            _sr_unsigned=true
            [ "$_sr_verified" = true ] && _sr_unsigned=false
            _sr_key_changed=false
            [ "$_sr_code" = key_changed ] && _sr_key_changed=true
            _sr_sig_verified=false
            [ "$_sr_verified" = true ] && _sr_sig_verified=true
            _sr_sig_status=unsigned
            if [ "$_sr_verified" = true ]; then
                _sr_sig_status=verified
            elif [ "$_sr_code" = bad_signature ] || [ "$_sr_code" = key_changed ]; then
                _sr_sig_status=invalid
            fi
        fi
        "$JQ" -cn \
            --arg id "$_sr_id" \
            --arg name "$local_name" \
            --arg url "$local_url" \
            --argjson official "$local_official" \
            --argjson featured "$local_featured" \
            --argjson bundled "$local_bundled" \
            --argjson enabled "$local_enabled" \
            --argjson removable "$local_removable" \
            --arg kind "$local_kind" \
            --argjson verified "$_sr_verified" \
            --argjson stale "$_sr_stale" \
            --arg status "$_sr_status" \
            --arg error "$_sr_error" \
            --argjson error_code "$_sr_code_json" \
            --argjson http_status "$_sr_http_json" \
            --argjson last_success "$_sr_ls_json" \
            --argjson last_attempt "$_sr_la_json" \
            --argjson last_sync "$_sr_last_success_ts" \
            --argjson fingerprint "$_sr_fp_json" \
            --argjson key_fingerprint "$_sr_fp_json" \
            --arg description "$_sr_desc" \
            --argjson package_count "$_sr_count" \
            --argjson browse_only "$_sr_browse_only" \
            --argjson unsigned "$_sr_unsigned" \
            --argjson key_changed "$_sr_key_changed" \
            --argjson signature_verified "$_sr_sig_verified" \
            --arg signature_status "$_sr_sig_status" \
            --argjson trusted_unsigned "$_sr_trusted_unsigned" \
            --argjson install_allowed "$_sr_install_allowed" '
            {id:$id,name:$name,url:$url,official:$official,featured:$featured,bundled:$bundled,enabled:$enabled,
             removable:$removable,kind:$kind,
             verified:$verified,stale:$stale,status:$status,error:$error,
             error_code:$error_code,http_status:$http_status,
             last_success:$last_success,last_attempt:$last_attempt,
             last_sync:$last_sync,fingerprint:$fingerprint,
             key_fingerprint:$key_fingerprint,
             browse_only:$browse_only,unsigned:$unsigned,
             key_changed:$key_changed,signature_verified:$signature_verified,
             signature_status:$signature_status,
             trusted_unsigned:$trusted_unsigned,
             install_allowed:$install_allowed,
             description:$description,package_count:$package_count}' >> "$_sr_rows" || return 1
        _sr_i=$((_sr_i + 1))
    done
    "$JQ" -s '.' "$_sr_rows"
    _sr_rc=$?
    rm -f "$_sr_rows" "$_sr_caches"
    return "$_sr_rc"
}

list_sources() {
    source_rows "$@"
}

merged_catalog() {
    _mc_ids=''
    for _mc_sid in $(enabled_ids); do
        if sources_cache_displayable "$_mc_sid"; then
            _mc_ids="$_mc_ids $_mc_sid"
        fi
    done
    _mc_rows=$(sources_tmp_path catalog_rows)
    : > "$_mc_rows" || return 1
    if [ -n "$_mc_ids" ]; then
        sources_package_rows $_mc_ids > "$_mc_rows" || {
            rm -f "$_mc_rows"
            return 1
        }
    fi
    "$JQ" -s '{schema_version:1,packages:.}' "$_mc_rows"
    _mc_rc=$?
    rm -f "$_mc_rows"
    return "$_mc_rc"
}

select_index() {
    _sl_sel_id=$1 _sl_want_sid=${2:-}
    ensure_sources_file || return 1
    for _sl_sid in $(enabled_ids); do
        [ -z "$_sl_want_sid" ] || [ "$_sl_sid" = "$_sl_want_sid" ] || continue
        sources_cache_installable "$_sl_sid" || continue
        _sl_index=$SOURCES_CACHE/$_sl_sid.json
        if "$JQ" -e --arg id "$_sl_sel_id" 'any(.packages[]; .id == $id)' "$_sl_index" >/dev/null 2>&1; then
            sid=$_sl_sid
            index=$_sl_index
            return 0
        fi
    done
    sources_hard_fail 'Package unavailable in enabled source caches.'
}

rebuild_merged_cache() {
    _rmc_tmp="$RUN/cache/index.$$.tmp"
    mkdir -p "$RUN/cache" 2>/dev/null || sources_hard_fail 'Cannot publish catalog.'
    if merged_catalog > "$_rmc_tmp" 2>/dev/null && chmod 644 "$_rmc_tmp" 2>/dev/null &&
        mv -f "$_rmc_tmp" "$MERGED_CACHE"; then
        return 0
    fi
    rm -f "$_rmc_tmp"
    sources_hard_fail 'Cannot publish catalog.'
}

installed_source() {
    _ins_p=$1
    if [ -e "$_ins_p/metadata.json" ] && [ ! -L "$_ins_p/metadata.json" ]; then
        _ins_meta=$("$JQ" -ce 'if has("source_id") then
            {source_id,source_name,official:(.official == true)} else
            {source_id:"official",source_name:"Nactopus Demo Source",official:true} end' "$_ins_p/metadata.json") || return 1
    else
        _ins_meta='{"source_id":"official","source_name":"Nactopus Demo Source","official":true}'
    fi
    _ins_sid=$(printf '%s' "$_ins_meta" | "$JQ" -r '.source_id')
    _ins_ver=false
    [ -r "$SOURCES_STATUS" ] && _ins_ver=$(sources_status_verified_now "$_ins_sid")
    [ "$_ins_ver" = true ] || _ins_ver=false
    printf '%s' "$_ins_meta" | "$JQ" -c --argjson v "$_ins_ver" '. + {verified:$v}'
}

# ---------------------------------------------------------------------------
# Source enable/disable/remove and full sync (standalone/CLI helpers)
# ---------------------------------------------------------------------------

sources_set_enabled() {
    _sse_id=$1 _sse_enable=$2
    ensure_sources_file || return 1
    sources_valid_id "$_sse_id" || return 1
    "$JQ" -e --arg id "$_sse_id" 'any(.sources[]; .id == $id)' "$SOURCES_FILE" >/dev/null 2>&1 || return 1
    sources_lock_acquire || return 1
    save_sources --arg id "$_sse_id" --argjson en "$_sse_enable" \
        '(.sources[] | select(.id == $id)).enabled = $en' "$SOURCES_FILE"
    rebuild_merged_cache >/dev/null 2>&1 || :
    sources_lock_release
    return 0
}

source_enable() {
    [ $# -eq 1 ] || return 1
    sources_set_enabled "$1" true || return 1
    "$JQ" -n --arg id "$1" --arg cmd source-enable '{ok:true,source_id:$id,command:$cmd}'
}

source_disable() {
    [ $# -eq 1 ] || return 1
    sources_set_enabled "$1" false || return 1
    "$JQ" -n --arg id "$1" --arg cmd source-disable '{ok:true,source_id:$id,command:$cmd}'
}

source_remove() {
    [ $# -eq 1 ] || return 1
    _srm_id=$1
    ensure_sources_file || return 1
    sources_valid_id "$_srm_id" || return 1
    if [ "$_srm_id" = nactopus ]; then
        printf '%s\n' 'Cannot remove the built-in Nactopus source.' >&2
        return 1
    fi
    "$JQ" -e --arg id "$_srm_id" 'any(.sources[]; .id == $id)' "$SOURCES_FILE" >/dev/null 2>&1 || return 1
    sources_lock_acquire || return 1
    _srm_url=$("$JQ" -r --arg id "$_srm_id" '.sources[] | select(.id == $id) | .url' "$SOURCES_FILE")
    _srm_ident=$(sources_identity "$_srm_url")
    # Preserve origin binding (and pin file) across removal.
    save_sources --arg id "$_srm_id" --arg ident "$_srm_ident" \
        '.bindings = ((if (.bindings | type) == "object" then .bindings else {} end) + {($id): $ident}) |
         del(.sources[] | select(.id == $id))' "$SOURCES_FILE"
    rm -f "$SOURCES_CACHE/$_srm_id.json" 2>/dev/null || :
    sources_status_remove "$_srm_id" || :
    rebuild_merged_cache >/dev/null 2>&1 || :
    sources_lock_release
    "$JQ" -n --arg id "$_srm_id" --arg cmd source-remove '{ok:true,source_id:$id,command:$cmd}'
}

sources_sync_all() {
    ensure_sources_file || return 1
    _ssa_fresh=0 _ssa_self_fresh=0 _ssa_valid=0 _ssa_rejected=false
    for _ssa_sid in $(enabled_ids); do
        _ssa_url=$("$JQ" -r --arg id "$_ssa_sid" '.sources[] | select(.id == $id) | .url' "$SOURCES_FILE")
        _ssa_kind=$("$JQ" -r --arg id "$_ssa_sid" '.sources[] | select(.id == $id) | .kind // "catalog"' "$SOURCES_FILE")
        if sync_one_source "$_ssa_sid" "$_ssa_url"; then
            if [ "$_ssa_kind" = self_update ]; then
                _ssa_self_fresh=$((_ssa_self_fresh + 1))
            else
                _ssa_fresh=$((_ssa_fresh + 1))
            fi
        else
            case $_ssa_reason in
                'Download failed.') ;;
                *) _ssa_rejected=true ;;
            esac
            [ "$_ssa_status" = stale ] || continue
        fi
        _ssa_valid=$((_ssa_valid + 1))
    done
    if [ "$_ssa_fresh" -eq 0 ] && [ "$_ssa_self_fresh" -eq 0 ]; then
        printf 'false' > "$RUN/online"
    else
        printf 'true' > "$RUN/online"
    fi
    rebuild_merged_cache || return 1
    [ "$_ssa_valid" -gt 0 ] || { printf '%s\n' 'Offline and no valid cached index is available.' >&2; return 1; }
    if [ "$_ssa_fresh" -eq 0 ] && [ "$_ssa_rejected" = true ]; then
        printf '%s\n' 'Catalog verification failed. Previous cache retained.' >&2
        return 1
    fi
    cat "$MERGED_CACHE"
}

# ---------------------------------------------------------------------------
# Standalone CLI
# ---------------------------------------------------------------------------

if [ "${0##*/}" = "sources.sh" ] || [ "${NACTOPUS_SOURCES_MAIN:-0}" = 1 ]; then
    sources_load_conf
    INDEX_URL=${NACTOPUS_INDEX_URL:-$SOURCES_DEFAULT_INDEX}
    if [ -z "${JQ:-}" ] || [ ! -x "${JQ:-/nonexistent}" ]; then
        if [ -x "$ROOT/bin/jq" ]; then JQ=$ROOT/bin/jq; else JQ=$(sources_find_cmd jq 2>/dev/null || :); fi
    fi
    if [ -z "${JQ:-}" ] || [ ! -x "$JQ" ]; then
        printf '%s\n' 'jq is required: install /opt/nactopus/bin/jq.' >&2
        exit 1
    fi
    for _sm_path in "$RUN" "$RUN/cache" "$RUN/cache/sources" "$SOURCES_TOKEN_DIR" "$SOURCES_MUTATION_LOCK"; do
        [ ! -L "$_sm_path" ] || { printf '%s\n' 'Unsafe source runtime symlink.' >&2; exit 1; }
    done
    sources_ensure_runtime || { printf '%s\n' 'Cannot create source runtime directories.' >&2; exit 1; }
    trap 'sources_lock_release' EXIT HUP INT TERM
    _sm_cmd=${1:-}
    [ $# -gt 0 ] && shift
    case $_sm_cmd in
        source-preview)
            [ $# -eq 1 ] || { printf '%s\n' 'Usage: source-preview URL' >&2; exit 2; }
            source_preview "$1" ;;
        source-add)
            [ $# -ge 1 ] && [ $# -le 2 ] || { printf '%s\n' 'Usage: source-add URL [name]' >&2; exit 2; }
            source_add "$@" ;;
        source-confirm)
            [ $# -ge 2 ] && [ $# -le 3 ] || { printf '%s\n' 'Usage: source-confirm URL TOKEN FINGERPRINT' >&2; exit 2; }
            source_confirm "$1" "$2" "${3:-}" ;;
        sources)
            [ $# -eq 0 ] || { printf '%s\n' 'Usage: sources' >&2; exit 2; }
            ensure_sources_file
            list_sources ;;
        source-rows)
            [ $# -eq 0 ] || { printf '%s\n' 'Usage: source-rows' >&2; exit 2; }
            if ! list_sources; then exit 1; fi ;;
        sync)
            [ $# -eq 0 ] || { printf '%s\n' 'Usage: sync' >&2; exit 2; }
            sources_sync_all ;;
        source-enable|source-disable|source-remove)
            [ $# -eq 1 ] || { printf '%s\n' "Usage: $_sm_cmd ID" >&2; exit 2; }
            case $_sm_cmd in
                source-enable) source_enable "$1" ;;
                source-disable) source_disable "$1" ;;
                source-remove) source_remove "$1" ;;
            esac ;;
        '')
            printf '%s\n' 'Usage: sources.sh {source-preview|source-add|source-confirm|sources|sync|source-enable|source-disable|source-remove} ...' >&2
            exit 2 ;;
        *)
            printf '%s\n' "Unknown source command: $_sm_cmd" >&2
            exit 2 ;;
    esac
    _sm_rc=$?
    sources_lock_release
    exit $_sm_rc
fi
