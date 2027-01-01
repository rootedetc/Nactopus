#!/bin/sh
set -eu
ROOT=${NACTOPUS_ROOT:-}
PROC=${NACTOPUS_PROC:-/proc}
SYSTEMCTL=${NACTOPUS_SYSTEMCTL:-systemctl}
usage() { echo "Usage: $0 [--no-reboot] [--reinstall]" >&2; exit 2; }
reboot_after=1
reinstall=0
while [ "$#" -gt 0 ]; do
    case $1 in
        --no-reboot) reboot_after=0 ;;
        --reinstall) reinstall=1 ;;
        *) usage ;;
    esac
    shift
done
if ! { [ -n "$ROOT" ] && [ "${NACTOPUS_TEST_MODE:-0}" = 1 ]; }; then
    [ "$(id -u)" = 0 ] || { echo 'Run as root' >&2; exit 1; }
fi
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PKG=$(dirname "$HERE")
DEST=$ROOT/opt/nactopus
UNITS=$ROOT/etc/systemd/system
UI=$ROOT/mnt/mmc_ovip/media/datastore/ui/HMIApplications
if [ ! -d "$UI" ] && [ -d "$ROOT/media/datastore/ui/HMIApplications" ]; then
    UI=$ROOT/media/datastore/ui/HMIApplications
fi
# Do not infer firmware from a single QML page. Accept the version file, the
# system os-release BUILD_ID or an explicit environment override.
VERSION_FILE=${NACTOPUS_FIRMWARE_FILE:-$ROOT/etc/nactopus-firmware-version}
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
root_ro() {
    [ -z "$ROOT" ] || return 1
    awk '$2=="/" {o=$4} END {exit o !~ /(^|,)ro(,|$)/}' "$PROC/mounts" 2>/dev/null
}
SERVICES="nactopusd nactopus-guard nactopus-overlay nactopus-rescue-watch nactopus-rescue"
WANTS=$UNITS/oip-cpi-mandatory.target.wants
orig_ro=0
if [ -z "$ROOT" ] && root_ro; then orig_ro=1; fi
restore_root() {
    [ "$orig_ro" = 1 ] || return 0
    root_ro && return 0
    sync
    if ! mount -o remount,ro / || ! root_ro; then
        echo 'CRITICAL: could not restore read-only root filesystem' >&2
        return 1
    fi
}
writable() {
    if [ "$orig_ro" = 1 ] && root_ro; then
        mount -o remount,rw / || return 1
    fi
    if "$@"; then w_code=0; else w_code=$?; fi
    sync
    restore_root || return 1
    return "$w_code"
}
remove_units() {
    for u in $SERVICES; do
        for f in "$WANTS/$u.service" "$UNITS/$u.service"; do
            rm -f "$f" || return 1
            [ ! -e "$f" ] && [ ! -L "$f" ] || return 1
        done
    done
    return 0
}
install_units() {
    mkdir -p "$WANTS" || return 1
    for u in $SERVICES; do
        cp "$HERE/systemd/$u.service" "$UNITS/$u.service" || return 1
        ln -s "/etc/systemd/system/$u.service" "$WANTS/$u.service" || return 1
        [ -s "$UNITS/$u.service" ] && [ -L "$WANTS/$u.service" ] || return 1
    done
}
install_units_replace() {
    mkdir -p "$WANTS" || return 1
    for u in $SERVICES; do
        _tmp="$UNITS/.$u.service.new.$$"
        cp "$HERE/systemd/$u.service" "$_tmp" || return 1
        chmod 644 "$_tmp" || return 1
        mv -f "$_tmp" "$UNITS/$u.service" || { rm -f "$_tmp"; return 1; }
        _link="$WANTS/$u.service"
        _target="/etc/systemd/system/$u.service"
        if [ ! -L "$_link" ] || [ "$(readlink "$_link" 2>/dev/null || :)" != "$_target" ]; then
            rm -f "$_link" || return 1
            ln -s "$_target" "$_link" || return 1
        fi
        [ -s "$UNITS/$u.service" ] && [ -L "$_link" ] || return 1
    done
    return 0
}
valid_component() {
    case $1 in
        system|daemon|ui|pages|bin|VERSION|firmware|wave) return 0 ;;
    esac
    return 1
}
valid_internal_name() {
    case $1 in
        .nactopus-reinstall-*) ;;
        *) return 1 ;;
    esac
    case $1 in
        */*|*..*) return 1 ;;
    esac
    return 0
}
restore_etc_from_meta() {
    _rmeta=$1
    [ -f "$_rmeta/etc-added" ] || return 0
    while IFS= read -r _entry; do
        [ -n "$_entry" ] || continue
        case $_entry in
            conf) rm -f "$DEST/etc/nactopus.conf" || return 1 ;;
            sources) rm -f "$DEST/etc/sources.json" || return 1 ;;
            ca)
                if [ -f "$_rmeta/etc-ca-bundle.old" ]; then
                    cp "$_rmeta/etc-ca-bundle.old" "$DEST/etc/.ca-bundle.restore.$$" || return 1
                    chmod 644 "$DEST/etc/.ca-bundle.restore.$$" || return 1
                    mv -f "$DEST/etc/.ca-bundle.restore.$$" "$DEST/etc/ca-bundle.crt" || return 1
                else
                    rm -f "$DEST/etc/ca-bundle.crt" || return 1
                fi
                ;;
            key:*)
                _kb=${_entry#key:}
                case $_kb in ''|*/*|*..*) return 1 ;; esac
                rm -f "$DEST/etc/keys/$_kb" || return 1
                ;;
            *) echo 'Invalid reinstall etc rollback journal' >&2; return 1 ;;
        esac
    done < "$_rmeta/etc-added"
    return 0
}
_restore_units_body() {
    _m=$_RU_META
    [ -f "$_m/units-present" ] && [ -f "$_m/links-present" ] || return 1
    mkdir -p "$UNITS" "$WANTS" || return 1
    for u in $SERVICES; do
        if grep -qx "$u" "$_m/units-present" 2>/dev/null; then
            [ -f "$_m/units/$u.service" ] || return 1
            cp "$_m/units/$u.service" "$UNITS/.$u.service.restore.$$" || return 1
            chmod 644 "$UNITS/.$u.service.restore.$$" || return 1
            mv -f "$UNITS/.$u.service.restore.$$" "$UNITS/$u.service" || return 1
        else
            rm -f "$UNITS/$u.service" || return 1
        fi
        rm -f "$WANTS/$u.service" || return 1
        if grep -qx "$u" "$_m/links-present" 2>/dev/null; then
            [ -f "$_m/links/$u.service" ] || return 1
            _target=$(cat "$_m/links/$u.service") || return 1
            ln -s "$_target" "$WANTS/$u.service" || return 1
        fi
    done
    return 0
}
restore_units_from_meta() {
    [ -d "$1" ] || return 0
    _RU_META=$1
    if ! writable _restore_units_body; then return 1; fi
    "$SYSTEMCTL" daemon-reload || return 1
    return 0
}
recover_interrupted_swap() {
    _journal=$DEST/.nactopus-reinstall-journal
    [ ! -L "$_journal" ] || { echo 'Invalid reinstall journal symlink' >&2; return 1; }
    [ -f "$_journal" ] || return 0
    _stage= _old= _meta= _present= _absent=
    while IFS=' ' read -r _kind _value _extra || [ -n "${_kind:-}" ]; do
        [ -n "${_kind:-}" ] || continue
        if [ -n "${_extra:-}" ]; then
            echo 'Invalid reinstall journal entry' >&2
            return 1
        fi
        case $_kind in
            stage)
                valid_internal_name "$_value" || { echo 'Invalid reinstall journal stage' >&2; return 1; }
                [ -z "$_stage" ] || { echo 'Duplicate reinstall journal stage' >&2; return 1; }
                _stage=$_value
                ;;
            old)
                valid_internal_name "$_value" || { echo 'Invalid reinstall journal backup' >&2; return 1; }
                [ -z "$_old" ] || { echo 'Duplicate reinstall journal backup' >&2; return 1; }
                _old=$_value
                ;;
            meta)
                valid_internal_name "$_value" || { echo 'Invalid reinstall journal metadata' >&2; return 1; }
                [ -z "$_meta" ] || { echo 'Duplicate reinstall journal metadata' >&2; return 1; }
                _meta=$_value
                ;;
            present)
                valid_component "$_value" || { echo 'Invalid reinstall journal component' >&2; return 1; }
                _present="$_present $_value"
                ;;
            absent)
                valid_component "$_value" || { echo 'Invalid reinstall journal component' >&2; return 1; }
                _absent="$_absent $_value"
                ;;
            *) echo 'Unknown reinstall journal entry' >&2; return 1 ;;
        esac
    done < "$_journal"
    [ -n "$_stage" ] && [ -n "$_old" ] || { echo 'Incomplete reinstall journal' >&2; return 1; }
    if [ -n "$_meta" ] && [ -d "$DEST/$_meta" ] && [ ! -L "$DEST/$_meta" ]; then
        restore_etc_from_meta "$DEST/$_meta" || return 1
        if [ -f "$DEST/$_meta/units-changed" ]; then
            restore_units_from_meta "$DEST/$_meta" || return 1
        fi
    fi
    sync
    if [ -d "$DEST/$_old" ] && [ ! -L "$DEST/$_old" ]; then
        for _c in $_present; do
            if [ -e "$DEST/$_old/$_c" ] || [ -L "$DEST/$_old/$_c" ]; then
                rm -rf "$DEST/$_c" || return 1
                mv "$DEST/$_old/$_c" "$DEST/$_c" || return 1
            fi
        done
        for _c in $_absent; do
            rm -rf "$DEST/$_c" || return 1
        done
    fi
    rm -rf "$DEST/$_stage" "$DEST/$_old" "$_journal" || return 1
    if [ -n "$_meta" ]; then rm -rf "$DEST/$_meta" || return 1; fi
    sync
    return 0
}
probe_signing_capability() {
    _ossl=${NACTOPUS_OPENSSL:-}
    if [ -z "$_ossl" ]; then
        _ossl=$(find_cmd openssl 2>/dev/null) || {
            echo 'openssl not found on target; refusing install without SHA-256 signature verification support' >&2
            return 1
        }
    else
        case $_ossl in
            */*) ;;
            *) _ossl=$(find_cmd "$_ossl" 2>/dev/null) || {
                echo 'openssl not found on target; refusing install without SHA-256 signature verification support' >&2
                return 1
            } ;;
        esac
    fi
    if [ ! -f "$_ossl" ] || [ ! -x "$_ossl" ]; then
        echo 'openssl is not executable on target; refusing install without SHA-256 signature verification support' >&2
        return 1
    fi
    _probe_dir=${TMPDIR:-/tmp}/nactopus-openssl-probe.$$
    rm -rf "$_probe_dir"
    if ! (umask 077 && mkdir "$_probe_dir"); then
        echo 'cannot create target capability probe directory' >&2
        return 1
    fi
    _probe_rc=0
    if ! (
        umask 077
        printf 'Nactopus signing capability probe\n' > "$_probe_dir/data" &&
        "$_ossl" genrsa -out "$_probe_dir/key.pem" 3072 >/dev/null 2>&1 &&
        "$_ossl" rsa -in "$_probe_dir/key.pem" -pubout -out "$_probe_dir/pub.pem" >/dev/null 2>&1 &&
        "$_ossl" dgst -sha256 -sign "$_probe_dir/key.pem" -out "$_probe_dir/sig.bin" "$_probe_dir/data" >/dev/null 2>&1 &&
        "$_ossl" dgst -sha256 -verify "$_probe_dir/pub.pem" -signature "$_probe_dir/sig.bin" "$_probe_dir/data" >/dev/null 2>&1
    ); then
        _probe_rc=1
    fi
    rm -rf "$_probe_dir"
    if [ "$_probe_rc" -ne 0 ]; then
        echo 'Target OpenSSL lacks RSA-3072 SHA-256 signing verification support; refusing unsupported signing without downgrade' >&2
        return 1
    fi
    return 0
}
copy_system() {
    mkdir -p "$1" || return 1
    cp "$HERE"/*.sh "$1/" || return 1
    chmod 755 "$1/"*.sh || return 1
}
copy_daemon() {
    mkdir -p "$1" || return 1
    cp "$PKG/daemon/nactopusd.sh" "$PKG/daemon/nactopus-pkg.sh" "$1/" || return 1
    for _f in nactopus-prompt.sh sources.sh resolve.jq; do
        if [ -f "$PKG/daemon/$_f" ]; then
            cp "$PKG/daemon/$_f" "$1/$_f" || return 1
        fi
    done
    chmod 755 "$1/"*.sh || return 1
    if [ -f "$1/resolve.jq" ]; then chmod 644 "$1/resolve.jq" || return 1; fi
}
copy_bin() {
    mkdir -p "$1" || return 1
    for _b in curl jq; do
        if [ -f "$PKG/bin/$_b" ]; then
            cp "$PKG/bin/$_b" "$1/$_b" || return 1
            chmod 755 "$1/$_b" || return 1
        fi
    done
}
validate_bundle_keys() {
    if [ -e "$PKG/etc/keys" ] || [ -L "$PKG/etc/keys" ]; then
        [ -d "$PKG/etc/keys" ] && [ ! -L "$PKG/etc/keys" ] || {
            echo 'Invalid etc/keys directory' >&2
            return 1
        }
        for _key in "$PKG"/etc/keys/*; do
            [ -e "$_key" ] || [ -L "$_key" ] || continue
            _base=${_key##*/}
            case $_base in .*) continue ;; esac
            [ -f "$_key" ] && [ ! -L "$_key" ] || {
                echo "Refusing non-regular key file: $_base" >&2
                return 1
            }
            case $_base in
                *.pub) ;;
                *) echo "Refusing non-.pub key file: $_base" >&2; return 1 ;;
            esac
            case $_base in
                *[!A-Za-z0-9._-]*) echo "Invalid key file name: $_base" >&2; return 1 ;;
            esac
            if grep -q 'PRIVATE KEY' "$_key" 2>/dev/null; then
                echo 'Refusing private key material in etc/keys' >&2
                return 1
            fi
        done
    fi
    return 0
}
deploy_etc_files() {
    _etc_meta=${1:-}
    mkdir -p "$DEST/etc" || return 1
    if [ -f "$PKG/etc/sources.json" ] && [ ! -e "$DEST/etc/sources.json" ] && [ ! -L "$DEST/etc/sources.json" ]; then
        cp "$PKG/etc/sources.json" "$DEST/etc/.sources.json.new.$$" || return 1
        chmod 644 "$DEST/etc/.sources.json.new.$$" || return 1
        mv -f "$DEST/etc/.sources.json.new.$$" "$DEST/etc/sources.json" || return 1
        if [ -n "$_etc_meta" ]; then printf 'sources\n' >> "$_etc_meta/etc-added" || return 1; fi
    fi
    if [ -f "$PKG/etc/nactopus.conf" ] && [ ! -e "$DEST/etc/nactopus.conf" ] && [ ! -L "$DEST/etc/nactopus.conf" ]; then
        cp "$PKG/etc/nactopus.conf" "$DEST/etc/.nactopus.conf.new.$$" || return 1
        chmod 644 "$DEST/etc/.nactopus.conf.new.$$" || return 1
        mv -f "$DEST/etc/.nactopus.conf.new.$$" "$DEST/etc/nactopus.conf" || return 1
        if [ -n "$_etc_meta" ]; then printf 'conf\n' >> "$_etc_meta/etc-added" || return 1; fi
    fi
    if [ -f "$PKG/etc/ca-bundle.crt" ]; then
        cp "$PKG/etc/ca-bundle.crt" "$DEST/etc/.ca-bundle.crt.new.$$" || return 1
        chmod 644 "$DEST/etc/.ca-bundle.crt.new.$$" || return 1
        mv -f "$DEST/etc/.ca-bundle.crt.new.$$" "$DEST/etc/ca-bundle.crt" || return 1
        if [ -n "$_etc_meta" ]; then printf 'ca\n' >> "$_etc_meta/etc-added" || return 1; fi
    fi
    if [ -d "$PKG/etc/keys" ] && [ ! -L "$PKG/etc/keys" ]; then
        if [ ! -d "$DEST/etc/keys" ]; then
            mkdir -p "$DEST/etc/keys" || return 1
            chmod 755 "$DEST/etc/keys" || return 1
        fi
        for _key in "$PKG"/etc/keys/*; do
            [ -e "$_key" ] || [ -L "$_key" ] || continue
            _base=${_key##*/}
            case $_base in .*) continue ;; esac
            _dest="$DEST/etc/keys/$_base"
            if [ -e "$_dest" ] || [ -L "$_dest" ]; then
                [ -f "$_dest" ] && [ ! -L "$_dest" ] || {
                    echo "Invalid existing source key: $_base" >&2
                    return 1
                }
                continue
            fi
            cp "$_key" "$DEST/etc/keys/.$_base.new.$$" || return 1
            chmod 644 "$DEST/etc/keys/.$_base.new.$$" || return 1
            mv -f "$DEST/etc/keys/.$_base.new.$$" "$_dest" || return 1
            if [ -n "$_etc_meta" ]; then printf 'key:%s\n' "$_base" >> "$_etc_meta/etc-added" || return 1; fi
        done
    fi
    return 0
}
prepare_etc_meta() {
    : > "$meta/etc-added" || return 1
    if [ -f "$DEST/etc/ca-bundle.crt" ]; then
        cp "$DEST/etc/ca-bundle.crt" "$meta/etc-ca-bundle.old" || return 1
    fi
}
backup_units() {
    mkdir -p "$meta/units" "$meta/links" || return 1
    : > "$meta/units-present" || return 1
    : > "$meta/links-present" || return 1
    for u in $SERVICES; do
        if [ -f "$UNITS/$u.service" ] && [ ! -L "$UNITS/$u.service" ]; then
            cp "$UNITS/$u.service" "$meta/units/$u.service" || return 1
            printf '%s\n' "$u" >> "$meta/units-present" || return 1
        fi
        if [ -L "$WANTS/$u.service" ]; then
            readlink "$WANTS/$u.service" > "$meta/links/$u.service" || return 1
            printf '%s\n' "$u" >> "$meta/links-present" || return 1
        fi
    done
}
stage_code() {
    mkdir -p "$stage/system" "$stage/daemon" "$stage/ui" "$stage/pages" "$stage/bin" || return 1
    copy_system "$stage/system" || return 1
    copy_daemon "$stage/daemon" || return 1
    cp -R "$PKG/ui/." "$stage/ui/" || return 1
    cp -R "$PKG/pages/." "$stage/pages/" || return 1
    copy_bin "$stage/bin" || return 1
    if [ -f "$PKG/VERSION" ]; then
        cp "$PKG/VERSION" "$stage/VERSION" || return 1
        chmod 644 "$stage/VERSION" || return 1
    fi
    printf '%s\n' 44.07.33.32 > "$stage/firmware" || return 1
    if [ -f "$DEST/wave" ] && [ ! -L "$DEST/wave" ]; then
        cp "$DEST/wave" "$stage/wave" || return 1
    else
        printf '%s\n' 'Wave 4' > "$stage/wave" || return 1
    fi
    chmod 755 "$stage/system/"*.sh "$stage/daemon/"*.sh || return 1
    if [ -f "$stage/daemon/resolve.jq" ]; then chmod 644 "$stage/daemon/resolve.jq" || return 1; fi
    chmod 755 "$stage" "$stage/system" "$stage/daemon" "$stage/ui" "$stage/pages" "$stage/bin" || return 1
    chmod -R a+rX "$stage/ui" "$stage/pages" || return 1
}
committed=0
reinstall_active=0
fresh_install=1
units_started=0
stage=
old=
meta=
cleanup() {
    trap '' HUP INT TERM
    if [ "${committed:-0}" = 1 ]; then return 0; fi
    if [ "$reinstall_active" = 1 ]; then
        if [ -f "$DEST/.nactopus-reinstall-journal" ] || [ -L "$DEST/.nactopus-reinstall-journal" ]; then
            if recover_interrupted_swap; then
                :
            else
                echo 'Reinstall rollback failed; recovery journal retained' >&2
            fi
        else
            rm -rf "$stage" "$old" "$meta" 2>/dev/null || :
        fi
        return 0
    fi
    if [ "$units_started" = 1 ]; then
        writable remove_units || echo 'Unit rollback failed' >&2
        restore_root || return 1
        "$SYSTEMCTL" daemon-reload || :
    fi
    rm -rf "$DEST"
}
# Recover an interrupted previous code swap before validating the new bundle.
if [ -d "$DEST" ] && [ ! -L "$DEST" ] && { [ -f "$DEST/.nactopus-reinstall-journal" ] || [ -L "$DEST/.nactopus-reinstall-journal" ]; }; then
    if ! recover_interrupted_swap; then
        echo 'Could not recover an interrupted Nactopus reinstall' >&2
        exit 1
    fi
fi
firmware_ok=0
if [ -f "$VERSION_FILE" ] && [ "$(cat "$VERSION_FILE" 2>/dev/null || :)" = 44.07.33.32 ]; then
    firmware_ok=1
fi
if [ "$firmware_ok" -eq 0 ] && [ -f "$ROOT/etc/os-release" ]; then
    build_id=$(sed -n 's/^BUILD_ID=//p' "$ROOT/etc/os-release" 2>/dev/null | head -n 1 | tr -d '\r') || build_id=
    case $build_id in
        \"*\") build_id=${build_id#\"}; build_id=${build_id%\"} ;;
        \'*\') build_id=${build_id#\'}; build_id=${build_id%\'} ;;
    esac
    case $build_id in
        44.07.33.32|44.07.33.32_*|44.07.33.32-*) firmware_ok=1 ;;
    esac
fi
if [ "${NACTOPUS_FIRMWARE:-}" = 44.07.33.32 ]; then
    firmware_ok=1
fi
[ "$firmware_ok" -eq 1 ] || { echo "Firmware 44.07.33.32 not verified at $VERSION_FILE or $ROOT/etc/os-release" >&2; exit 1; }
[ -s "$PKG/pages/pages.txt" ] || { echo 'Run tools/make_pages.py <stock-folder> <pages-folder> first' >&2; exit 1; }
[ -f "$PKG/ui/NactopusApp.qml" ] || { echo 'Package lacks ui/NactopusApp.qml' >&2; exit 1; }
[ -f "$PKG/daemon/nactopusd.sh" ] && [ -f "$PKG/daemon/nactopus-pkg.sh" ] || { echo 'Package lacks daemon scripts' >&2; exit 1; }
validate_bundle_keys || exit 1
[ -f "$UI/Conn/Internet/qml/InternetHMILib/INTERNET_0006SkinLogic.qml" ] || { echo 'Applications page missing' >&2; exit 1; }
actual=$(md5sum < "$UI/Conn/Internet/qml/InternetHMILib/INTERNET_0006SkinLogic.qml" | cut -c1-32)
[ "$actual" = 0a06510926c00a3d4c36e57f58a03e47 ] || { echo 'Applications page is not the supported stock page' >&2; exit 1; }
if [ -e "$DEST" ] || [ -L "$DEST" ]; then
    if [ "$reinstall" = 1 ]; then
        [ -d "$DEST" ] && [ ! -L "$DEST" ] || { echo 'Existing /opt/nactopus is not a directory' >&2; exit 1; }
        if [ -e "$DEST/etc" ] || [ -L "$DEST/etc" ]; then
            [ -d "$DEST/etc" ] && [ ! -L "$DEST/etc" ] || { echo 'Unsafe existing /opt/nactopus/etc path' >&2; exit 1; }
        fi
        if [ -e "$DEST/etc/keys" ] || [ -L "$DEST/etc/keys" ]; then
            [ -d "$DEST/etc/keys" ] && [ ! -L "$DEST/etc/keys" ] || { echo 'Unsafe existing /opt/nactopus/etc/keys path' >&2; exit 1; }
        fi
        fresh_install=0
    else
        echo 'Existing installation detected. Back up packages/configuration, then uninstall and reinstall from the full installer; uninstall removes /opt/nactopus.' >&2
        exit 1
    fi
fi
for u in $SERVICES; do
    [ -s "$HERE/systemd/$u.service" ] || exit 1
    for f in "$UNITS/$u.service" "$WANTS/$u.service"; do
        if [ -e "$f" ] || [ -L "$f" ]; then
            if [ "$fresh_install" = 0 ]; then
                case $f in
                    "$UNITS/$u.service")
                        [ -f "$f" ] && [ ! -L "$f" ] || { echo "Unsafe existing unit: $f" >&2; exit 1; }
                        ;;
                    "$WANTS/$u.service")
                        [ -L "$f" ] || { echo "Unsafe existing unit link: $f" >&2; exit 1; }
                        ;;
                esac
            else
                echo "Already exists: $f" >&2
                exit 1
            fi
        fi
    done
done
probe_signing_capability || exit 1
trap cleanup 0
trap 'exit 1' HUP INT TERM
if [ "$fresh_install" = 1 ]; then
    mkdir -p "$DEST/etc" "$DEST/config" "$DEST/packages" \
        "$DEST/bin" "$DEST/ui" "$DEST/pages" "$DEST/daemon" "$DEST/system" "$DEST/state"
    chmod 700 "$DEST/config" "$DEST/state"
    deploy_etc_files || exit 1
    copy_system "$DEST/system" || exit 1
    cp -R "$PKG/pages/." "$DEST/pages/" || exit 1
    cp -R "$PKG/ui/." "$DEST/ui/" || exit 1
    copy_daemon "$DEST/daemon" || exit 1
    copy_bin "$DEST/bin" || exit 1
    if [ -f "$PKG/VERSION" ]; then
        cp "$PKG/VERSION" "$DEST/VERSION" || exit 1
        chmod 644 "$DEST/VERSION" || exit 1
    fi
    printf '%s\n' 44.07.33.32 > "$DEST/firmware"
    [ -e "$DEST/wave" ] || printf '%s\n' 'Wave 4' > "$DEST/wave"
    chmod 755 "$DEST/system/"*.sh "$DEST/daemon/"*.sh || exit 1
    if [ -f "$DEST/daemon/resolve.jq" ]; then chmod 644 "$DEST/daemon/resolve.jq" || exit 1; fi
    chmod 755 "$DEST" "$DEST/packages" "$DEST/ui" "$DEST/pages"
    chmod -R a+rX "$DEST/ui" "$DEST/pages"
    units_started=1
    writable install_units || exit 1
    "$SYSTEMCTL" daemon-reload || exit 1
    committed=1
    trap - 0 HUP INT TERM
    sync
    printf '%s\n' 'Nactopus installed.'
    if [ "$reboot_after" -eq 1 ]; then reboot; fi
    exit 0
fi
# Reinstall: keep persistent data (etc sources/conf/keys, packages, config,
# state) in place; stage new code and swap it with a recoverable journal.
reinstall_active=1
stage=$DEST/.nactopus-reinstall-stage
old=$DEST/.nactopus-reinstall-old
meta=$DEST/.nactopus-reinstall-meta
rm -rf "$stage" "$old" "$meta"
mkdir -p "$stage" "$old" "$meta" || exit 1
chmod 700 "$stage" "$old" "$meta"
stage_code || exit 1
backup_units || exit 1
prepare_etc_meta || exit 1
swap_components=
for _c in system daemon ui pages bin VERSION firmware wave; do
    if [ -e "$stage/$_c" ] || [ -L "$stage/$_c" ]; then
        swap_components="$swap_components $_c"
    fi
done
{
    printf 'stage .nactopus-reinstall-stage\n'
    printf 'old .nactopus-reinstall-old\n'
    printf 'meta .nactopus-reinstall-meta\n'
    for _c in $swap_components; do
        if [ -e "$DEST/$_c" ] || [ -L "$DEST/$_c" ]; then
            printf 'present %s\n' "$_c"
        else
            printf 'absent %s\n' "$_c"
        fi
    done
} > "$DEST/.nactopus-reinstall-journal.tmp" || exit 1
chmod 600 "$DEST/.nactopus-reinstall-journal.tmp" || exit 1
sync
mv -f "$DEST/.nactopus-reinstall-journal.tmp" "$DEST/.nactopus-reinstall-journal" || exit 1
sync
for _c in $swap_components; do
    if [ -e "$DEST/$_c" ] || [ -L "$DEST/$_c" ]; then
        mv "$DEST/$_c" "$old/$_c" || exit 1
    fi
    mv "$stage/$_c" "$DEST/$_c" || exit 1
done
sync
touch "$meta/units-changed" || exit 1
writable install_units_replace || exit 1
"$SYSTEMCTL" daemon-reload || exit 1
deploy_etc_files "$meta" || exit 1
sync
rm -f "$DEST/.nactopus-reinstall-journal" || exit 1
committed=1
sync
rm -rf "$stage" "$old" "$meta" || :
sync
trap - 0 HUP INT TERM
printf '%s\n' 'Nactopus reinstalled.'
if [ "$reboot_after" -eq 1 ]; then reboot; fi
