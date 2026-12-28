#!/bin/sh
# Nactopus package engine. stdout is JSON; diagnostics go to stderr.
umask 077
ROOT=${NACTOPUS_ROOT:-/opt/nactopus}
RUN=${NACTOPUS_RUN:-/tmp/nactopus}
INDEX_URL=${NACTOPUS_INDEX_URL:-}
JQ=${NACTOPUS_JQ:-$ROOT/bin/jq}
[ -x "$JQ" ] || JQ=$(command -v jq 2>/dev/null)
fail() { printf '%s\n' "$*" >&2; exit 1; }
[ -n "$JQ" ] || fail 'jq is required: install /opt/nactopus/bin/jq.'
mkdir -p "$ROOT/cache" "$ROOT/packages" "$ROOT/backups" "$RUN" || fail 'Cannot create storage directories.'
valid_id() { case $1 in ''|*[!a-zA-Z0-9._-]*|.*|*..*) return 1;; esac; [ ${#1} -le 80 ]; }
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
fetch() {
    url=$1 dest=$2
    case $url in https://*) ;; *) fail 'Only HTTPS downloads are supported.';; esac
    if [ -x "$ROOT/bin/curl" ]; then curlbin=$ROOT/bin/curl; else curlbin=$(command -v curl 2>/dev/null); fi
    [ -n "$curlbin" ] || { echo 'No curl available; install bundled curl and CA bundle.' >&2; return 1; }
    if [ -r "$ROOT/etc/ca-bundle.crt" ]; then
        "$curlbin" -fLsS --connect-timeout 10 --max-time 120 --proto '=https' --cacert "$ROOT/etc/ca-bundle.crt" -o "$dest" "$url"
    else
        "$curlbin" -fLsS --connect-timeout 10 --max-time 120 --proto '=https' -o "$dest" "$url"
    fi
}
index_ok() { "$JQ" -e 'type == "object" and (.packages | type == "array")' "$1" >/dev/null 2>&1; }
status() {
    fw=$(firmware)
    online=false; [ ! -f "$RUN/online" ] || online=$(cat "$RUN/online")
    case $online in true|false) ;; *) online=false;; esac
    list=$RUN/installed.$$
    : > "$list" || fail 'Cannot write status.'
    for p in "$ROOT"/packages/*; do
        [ -d "$p" ] || continue
        id=${p##*/}; valid_id "$id" || continue
        enabled=true; [ ! -e "$p/DISABLED" ] || enabled=false
        "$JQ" -cn --arg id "$id" --argjson enabled "$enabled" '{id:$id,enabled:$enabled}' >> "$list" || fail 'Cannot build status.'
    done
    "$JQ" -cn --arg fw "$fw" --argjson online "$online" --slurpfile packages "$list" '{online:$online,firmware:$fw,installed:$packages}'
    rm -f "$list"
}
case ${1:-} in
sync)
    [ $# = 1 ] || fail 'Usage: sync'
    tmp=$ROOT/cache/index.$$
    if [ -n "$INDEX_URL" ] && fetch "$INDEX_URL" "$tmp" && index_ok "$tmp"; then
        mv -f "$tmp" "$ROOT/cache/index.json" || fail 'Cannot save index.'
        printf true > "$RUN/online"
    else
        rm -f "$tmp"; printf false > "$RUN/online"
        index_ok "$ROOT/cache/index.json" || fail 'Offline and no valid cached index is available.'
        echo 'Offline: using cached index.' >&2
    fi
    cat "$ROOT/cache/index.json" ;;
status) [ $# = 1 ] || fail 'Usage: status'; status ;;
install)
    [ $# = 2 ] && valid_id "$2" || fail 'Usage: install <id>'
    id=$2; index=$ROOT/cache/index.json
    index_ok "$index" || fail 'No valid cached index; sync first.'
    [ ! -e "$ROOT/packages/$id" ] || fail 'Package already installed.'
    count=$("$JQ" --arg id "$id" '[.packages[] | select(.id == $id)] | length' "$index")
    [ "$count" = 1 ] || fail 'Package is missing or duplicated in index.'
    fw=$(firmware); [ "$fw" != unknown ] || fail 'Firmware is unknown; cannot check compatibility.'
    "$JQ" -e --arg id "$id" --arg fw "$fw" '.packages[] | select(.id == $id) | (.firmware | type == "array" and index($fw) != null)' "$index" >/dev/null || fail 'Package is incompatible with this firmware.'
    for p in "$ROOT"/packages/*; do
        [ -d "$p" ] || continue; other=${p##*/}
        "$JQ" -e --arg id "$id" --arg other "$other" '[.packages[] | select((.id == $id and ((.conflicts // []) | index($other) != null)) or (.id == $other and ((.conflicts // []) | index($id) != null)))] | length == 0' "$index" >/dev/null || fail "Package conflicts with $other."
        if [ -r "$p/metadata.json" ]; then "$JQ" -e --arg id "$id" '(.conflicts // []) | index($id) == null' "$p/metadata.json" >/dev/null || fail "Package conflicts with $other."; fi
    done
    url=$("$JQ" -r --arg id "$id" '.packages[] | select(.id == $id) | .url // empty' "$index")
    expected=$("$JQ" -r --arg id "$id" '.packages[] | select(.id == $id) | .sha256 // empty' "$index")
    case $expected in *[!0-9a-f]*|'') fail 'Invalid SHA-256 in index.';; esac
    [ ${#expected} = 64 ] || fail 'Invalid SHA-256 in index.'
    work=$ROOT/cache/install-$$; mkdir "$work" || fail 'Cannot create staging directory.'
    trap 'rm -rf "$work"' EXIT HUP INT TERM
    fetch "$url" "$work/archive.tar.gz" || fail 'Download failed; check TLS, CA bundle, clock and connectivity.'
    if command -v sha256sum >/dev/null 2>&1; then actual=$(sha256sum "$work/archive.tar.gz" | cut -d ' ' -f1); elif command -v openssl >/dev/null 2>&1; then actual=$(openssl dgst -sha256 "$work/archive.tar.gz" | sed 's/^.*= //'); else fail 'No SHA-256 tool available.'; fi
    [ "$actual" = "$expected" ] || fail 'SHA-256 mismatch.'
    # Reject paths outside the package and all links/devices before extraction.
    tar -tzf "$work/archive.tar.gz" > "$work/names" || fail 'Invalid archive.'
    tar -tvzf "$work/archive.tar.gz" > "$work/types" || fail 'Cannot inspect archive.'
    while IFS= read -r name; do case $name in ''|/*|../*|*/../*|*/..|*//*|*\\*) fail 'Unsafe archive path.';; esac; done < "$work/names"
    while IFS= read -r line; do case $line in -*|d*) ;; *) fail 'Archive contains a link or special file.';; esac; done < "$work/types"
    mkdir "$work/content" || fail 'Cannot stage package.'
    tar -xzf "$work/archive.tar.gz" -C "$work/content" || fail 'Extraction failed.'
    "$JQ" --arg id "$id" '.packages[] | select(.id == $id)' "$index" > "$work/content/metadata.json" || fail 'Cannot save metadata.'
    backup=$ROOT/backups/$id-$(date +%Y%m%d%H%M%S)-$$
    mkdir "$backup" || fail 'Cannot create pre-install backup.'
    if [ -d "$ROOT/config" ]; then cp -R "$ROOT/config" "$backup/config" || fail 'Pre-install backup failed.'; fi
    printf '%s\n' "$id" > "$backup/package-id" || fail 'Pre-install backup failed.'
    mv "$work/content" "$ROOT/packages/$id" || fail 'Cannot install package.'
    "$JQ" -n --arg id "$id" --arg backup "$backup" '{ok:true,id:$id,backup:$backup}' ;;
uninstall|enable|disable|apply|get-config|set-config)
    command=$1; [ $# -ge 2 ] && valid_id "$2" || fail 'Invalid package ID.'
    id=$2; p=$ROOT/packages/$id; [ -d "$p" ] || fail 'Package is not installed.'
    case $command in
        uninstall) [ $# = 2 ] || fail 'Usage: uninstall <id>'; rm -rf "$p" || fail 'Uninstall failed.';;
        enable) [ $# = 2 ] || fail 'Usage: enable <id>'; [ ! -e "$ROOT/state/tweaks-disabled" ] || fail 'Tweaks are disabled by rescue.'; rm -f "$p/DISABLED" || fail 'Enable failed.';;
        disable) [ $# = 2 ] || fail 'Usage: disable <id>'; : > "$p/DISABLED" || fail 'Disable failed.';;
        get-config) [ $# = 2 ] || fail 'Usage: get-config <id>'; if [ -f "$ROOT/config/$id.json" ]; then cat "$ROOT/config/$id.json"; else printf '{}\n'; fi; exit 0;;
        set-config) [ $# = 4 ] || fail 'Usage: set-config <id> <key> <value>'; valid_id "$3" || fail 'Invalid key.'; mkdir -p "$ROOT/config" || fail 'Cannot create config directory.'; cfg=$ROOT/config/$id.json; [ -f "$cfg" ] || printf '{}\n' > "$cfg"; if "$JQ" --arg key "$3" --arg value "$4" '.[$key] = $value' "$cfg" > "$cfg.$$"; then mv -f "$cfg.$$" "$cfg" || { rm -f "$cfg.$$"; fail 'Cannot save config.'; }; else rm -f "$cfg.$$"; fail 'Cannot save config.'; fi;;
        apply) [ $# = 2 ] || fail 'Usage: apply <id>'; [ ! -e "$ROOT/state/tweaks-disabled" ] || fail 'Tweaks are disabled by rescue.'; [ ! -e "$p/DISABLED" ] || fail 'Package is disabled.'; [ -f "$p/apply.sh" ] || fail 'Package has no apply.sh.'; (cd "$p" && NACTOPUS_CONFIG="$ROOT/config/$id.json" sh "$p/apply.sh") >&2 || fail 'Package apply failed.';;
    esac
    "$JQ" -n --arg id "$id" --arg command "$command" '{ok:true,id:$id,command:$command}' ;;
*) fail 'Unknown command.';;
esac
