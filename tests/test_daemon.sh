#!/bin/sh
# Automated test suite for Nactopus daemon (nactopusd.sh & nactopus-pkg.sh).
set -eu

REPO_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
PKG_SCRIPT="$REPO_DIR/daemon/nactopus-pkg.sh"
DAEMON_SCRIPT="$REPO_DIR/daemon/nactopusd.sh"

TEST_TMP=$(mktemp -d "${TMPDIR:-/tmp}/nactopus-test.XXXXXX")
DAEMON_PID=""

cleanup() {
    if [ -n "$DAEMON_PID" ]; then
        kill "$DAEMON_PID" 2>/dev/null || :
        wait "$DAEMON_PID" 2>/dev/null || :
    fi
    rm -rf "$TEST_TMP"
}
trap cleanup EXIT HUP INT TERM

PASS=0
FAIL=0

ok() {
    PASS=$((PASS + 1))
    printf '[PASS] %s\n' "$1"
}

fail_test() {
    FAIL=$((FAIL + 1))
    printf '[FAIL] %s\n' "$1" >&2
    exit 1
}

assert_eq() {
    if [ "$1" != "$2" ]; then
        fail_test "$3 (expected '$2', got '$1')"
    fi
    ok "$3"
}

assert_fail() {
    _desc=$1
    shift
    if "$@" >/dev/null 2>&1; then
        fail_test "$_desc (expected failure, but succeeded)"
    fi
    ok "$_desc"
}

sha256_of() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | cut -d ' ' -f1
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | cut -d ' ' -f1
    else
        openssl dgst -sha256 "$1" | sed 's/^.*= //'
    fi
}

compute_payload_hash() {
    _dir=$1
    _list="$TEST_TMP/pl.$$"
    : > "$_list"
    (cd "$_dir" && find payload -type f -print | sed 's|^\./||' | LC_ALL=C sort) | while IFS= read -r _f; do
        _h=$(sha256_of "$_dir/$_f")
        printf '%s  %s\n' "$_h" "$_f" >> "$_list"
    done
    sha256_of "$_list"
    rm -f "$_list"
}

# Setup isolated ROOT, RUN, FIXTURES, and mock curl
ROOT="$TEST_TMP/root"
RUN="$TEST_TMP/run"
FIXTURES="$TEST_TMP/fixtures"
mkdir -p "$ROOT/bin" "$ROOT/etc" "$ROOT/daemon" "$RUN" "$FIXTURES"

cp "$REPO_DIR/etc/nactopus.conf" "$ROOT/etc/nactopus.conf"

# Mock curl: maps https://mock.local/<path> to $FIXTURES/<path>
cat > "$ROOT/bin/curl" <<EOF
#!/bin/sh
_out=""
_url=""
while [ \$# -gt 0 ]; do
    case \$1 in
        -o) _out=\$2; shift 2 ;;
        https://*) _url=\$1; shift ;;
        *) shift ;;
    esac
done
[ -n "\$_out" ] && [ -n "\$_url" ] || exit 1
_rel=\${_url#https://mock.local/}
case \$_url in
    https://raw.githubusercontent.com/alice/nac-repo/main/index.json|https://raw.githubusercontent.com/alice/nac_repo/main/index.json) _rel=alice.json ;;
    https://raw.githubusercontent.com/alice/nac-repo/main/index.json.sig) _rel=alice.json.sig ;;
esac
[ -f "$FIXTURES/\$_rel" ] || exit 1
if [ -n "\${MOCK_CURL_DELAY:-}" ]; then
    sleep "\$MOCK_CURL_DELAY"
fi
cp "$FIXTURES/\$_rel" "\$_out"
EOF
chmod +x "$ROOT/bin/curl"

export NACTOPUS_ROOT="$ROOT"
export NACTOPUS_RUN="$RUN"
export NACTOPUS_PKG="$PKG_SCRIPT"
export NACTOPUS_FIRMWARE="44.07.33.32"
export NACTOPUS_HARDWARE="vp2"
export NACTOPUS_WAVE="Wave 4"
export NACTOPUS_INDEX_URL="https://mock.local/index.json"

# Helper to build a valid package archive and return archive sha256 + payload sha256
# Usage: build_pkg <out_tgz> <id> <name> <version> <fw> <hw_json> <conflicts_json> <req_reboot> <schema_json> <apply_body> [extra_payload_bytes]
build_pkg() {
    _tgz=$1 _id=$2 _name=$3 _ver=$4 _fw=$5 _hw=$6 _conf=$7 _reb=$8 _schema=$9
    shift 9
    _apply_body=$1
    _extra_bytes=${2:-0}

    _stage="$TEST_TMP/stage-$_id-$_ver-$$"
    rm -rf "$_stage"
    mkdir -p "$_stage/payload"
    printf 'PNGDATA-%s-%s\n' "$_id" "$_ver" > "$_stage/payload/icon.png"
    if [ "$_extra_bytes" -gt 0 ] 2>/dev/null; then
        dd if=/dev/zero of="$_stage/payload/big.bin" bs=1 count="$_extra_bytes" 2>/dev/null
    fi
    _pl_sha=$(compute_payload_hash "$_stage")

    jq -n \
        --arg id "$_id" \
        --arg name "$_name" \
        --arg ver "$_ver" \
        --arg fw "$_fw" \
        --argjson hw "$_hw" \
        --argjson conf "$_conf" \
        --argjson reb "$_reb" \
        --argjson schema "$_schema" \
        --arg sha "$_pl_sha" \
        '{
            id: $id,
            name: $name,
            author: "Test Author",
            description: "Test package description",
            version: $ver,
            category: "utility",
            icon: "payload/icon.png",
            firmware: [$fw],
            hardware: $hw,
            conflicts: $conf,
            sha256: $sha,
            requires_reboot: $reb,
            settings_schema: $schema
        }' > "$_stage/manifest.json"

    for _h in install.sh enable.sh disable.sh uninstall.sh; do
        printf '#!/bin/sh\necho "%s:%s" >> "%s/hook.log"\nexit 0\n' "$_id" "$_h" "$TEST_TMP" > "$_stage/$_h"
        chmod +x "$_stage/$_h"
    done
    printf '#!/bin/sh\n%s\n' "$_apply_body" > "$_stage/apply.sh"
    chmod +x "$_stage/apply.sh"

    (cd "$_stage" && tar -czf "$_tgz" manifest.json install.sh enable.sh apply.sh disable.sh uninstall.sh payload)
    _arc_sha=$(sha256_of "$_tgz")
    printf '%s %s\n' "$_arc_sha" "$_pl_sha"
    rm -rf "$_stage"
}

SCHEMA_V1='[
  {"key":"enabled_opt","label":"Enable opt","type":"toggle","default":true},
  {"key":"level","label":"Level","type":"slider","min":10,"max":100,"step":5,"default":50},
  {"key":"mode","label":"Mode","type":"select","options":["fast","slow"],"default":"fast"}
]'

SCHEMA_V2='[
  {"key":"enabled_opt","label":"Enable opt","type":"toggle","default":true},
  {"key":"level","label":"Level","type":"slider","min":10,"max":100,"step":5,"default":50},
  {"key":"mode","label":"Mode","type":"select","options":["fast","slow"],"default":"fast"},
  {"key":"new_flag","label":"New flag","type":"toggle","default":false}
]'

APPLY_V1='
[ "$NACTOPUS_CONFIG" != "$NACTOPUS_ROOT/config/demo_pkg.json" ] || exit 1
[ "$(ls -ld "$NACTOPUS_CONFIG" | cut -c1-10)" = "-r--r--r--" ] || exit 1
if [ -f "'"$TEST_TMP"'/fail_apply" ]; then exit 1; fi
if [ -f "'"$TEST_TMP"'/fail_new" ] && grep -q new_flag "$NACTOPUS_CONFIG"; then exit 1; fi
cat "$NACTOPUS_CONFIG" > "'"$TEST_TMP"'/applied.json"
exit 0
'

# Build demo_pkg v1.0.0 and v1.1.0
read -r ARC_V1 PL_V1 <<EOF
$(build_pkg "$FIXTURES/demo_pkg-1.0.0.tar.gz" "demo_pkg" "Demo Pkg" "1.0.0" "44.07.33.32" '["vp2"]' '[]' true "$SCHEMA_V1" "$APPLY_V1")
EOF

read -r ARC_V2 PL_V2 <<EOF
$(build_pkg "$FIXTURES/demo_pkg-1.1.0.tar.gz" "demo_pkg" "Demo Pkg" "1.1.0" "44.07.33.32" '["vp2"]' '[]' true "$SCHEMA_V2" "$APPLY_V1")
EOF

# Build conflicting package
read -r ARC_CONF PL_CONF <<EOF
$(build_pkg "$FIXTURES/conflict_pkg-1.0.0.tar.gz" "conflict_pkg" "Conflict Pkg" "1.0.0" "44.07.33.32" '[]' '["demo_pkg"]' false '[]' 'exit 0')
EOF

# Build wrong-fw, wrong-hw, hung-hook, big-archive packages
read -r ARC_FW PL_FW <<EOF
$(build_pkg "$FIXTURES/bad_fw-1.0.0.tar.gz" "bad_fw" "Bad FW" "1.0.0" "99.99.99.99" '[]' '[]' false '[]' 'exit 0')
EOF

read -r ARC_HW PL_HW <<EOF
$(build_pkg "$FIXTURES/bad_hw-1.0.0.tar.gz" "bad_hw" "Bad HW" "1.0.0" "44.07.33.32" '["cirocco"]' '[]' false '[]' 'exit 0')
EOF

read -r ARC_HUNG PL_HUNG <<EOF
$(build_pkg "$FIXTURES/hung_pkg-1.0.0.tar.gz" "hung_pkg" "Hung Pkg" "1.0.0" "44.07.33.32" '[]' '[]' false '[]' 'sleep 15 &
echo $! > "$NACTOPUS_RUN/hung-child"
wait' )
EOF

read -r ARC_BIG PL_BIG <<EOF
$(build_pkg "$FIXTURES/big_pkg-1.0.0.tar.gz" "big_pkg" "Big Pkg" "1.0.0" "44.07.33.32" '[]' '[]' false '[]' 'exit 0' 65536)
EOF

# Build catalog v1
write_index() {
    _demo_ver=$1 _demo_url=$2 _demo_arc=$3 _demo_pl=$4 _demo_schema=$5
    jq -n \
        --arg dver "$_demo_ver" --arg durl "$_demo_url" --arg darc "$_demo_arc" --arg dpl "$_demo_pl" --argjson dschema "$_demo_schema" \
        --arg carc "$ARC_CONF" --arg cpl "$PL_CONF" \
        --arg fwarc "$ARC_FW" --arg fwpl "$PL_FW" \
        --arg hwarc "$ARC_HW" --arg hwpl "$PL_HW" \
        --arg harc "$ARC_HUNG" --arg hpl "$PL_HUNG" \
        --arg barc "$ARC_BIG" --arg bpl "$PL_BIG" \
        '{
          schema_version: 1,
          packages: [
            {
              id:"demo_pkg", name:"Demo Pkg", author:"Test Author", description:"Test package description",
              version:$dver, category:"utility", icon:"payload/icon.png",
              firmware:["44.07.33.32"], hardware:["vp2"], conflicts:[],
              payload_sha256:$dpl, requires_reboot:true, settings_schema:$dschema,
              example:false, url:$durl, sha256:$darc
            },
            {
              id:"example_pkg", name:"Example Pkg", author:"Test Author", description:"Example only",
              version:"1.0.0", category:"utility", icon:"payload/icon.png",
              firmware:["44.07.33.32"], hardware:[], conflicts:[],
              payload_sha256:"0000000000000000000000000000000000000000000000000000000000000000",
              requires_reboot:false, settings_schema:[],
              example:true, url:null, sha256:"0000000000000000000000000000000000000000000000000000000000000000"
            },
            {
              id:"conflict_pkg", name:"Conflict Pkg", author:"Test Author", description:"Test package description",
              version:"1.0.0", category:"utility", icon:"payload/icon.png",
              firmware:["44.07.33.32"], hardware:[], conflicts:["demo_pkg"],
              payload_sha256:$cpl, requires_reboot:false, settings_schema:[],
              example:false, url:"https://mock.local/conflict_pkg-1.0.0.tar.gz", sha256:$carc
            },
            {
              id:"bad_fw", name:"Bad FW", author:"Test Author", description:"Test package description",
              version:"1.0.0", category:"utility", icon:"payload/icon.png",
              firmware:["99.99.99.99"], hardware:[], conflicts:[],
              payload_sha256:$fwpl, requires_reboot:false, settings_schema:[],
              example:false, url:"https://mock.local/bad_fw-1.0.0.tar.gz", sha256:$fwarc
            },
            {
              id:"bad_hw", name:"Bad HW", author:"Test Author", description:"Test package description",
              version:"1.0.0", category:"utility", icon:"payload/icon.png",
              firmware:["44.07.33.32"], hardware:["cirocco"], conflicts:[],
              payload_sha256:$hwpl, requires_reboot:false, settings_schema:[],
              example:false, url:"https://mock.local/bad_hw-1.0.0.tar.gz", sha256:$hwarc
            },
            {
              id:"hung_pkg", name:"Hung Pkg", author:"Test Author", description:"Test package description",
              version:"1.0.0", category:"utility", icon:"payload/icon.png",
              firmware:["44.07.33.32"], hardware:[], conflicts:[],
              payload_sha256:$hpl, requires_reboot:false, settings_schema:[],
              example:false, url:"https://mock.local/hung_pkg-1.0.0.tar.gz", sha256:$harc
            },
            {
              id:"big_pkg", name:"Big Pkg", author:"Test Author", description:"Test package description",
              version:"1.0.0", category:"utility", icon:"payload/icon.png",
              firmware:["44.07.33.32"], hardware:[], conflicts:[],
              payload_sha256:$bpl, requires_reboot:false, settings_schema:[],
              example:false, url:"https://mock.local/big_pkg-1.0.0.tar.gz", sha256:$barc
            },
            {
              id:"bad_arc_sha", name:"Bad Arc", author:"Test Author", description:"Test package description",
              version:"1.0.0", category:"utility", icon:"payload/icon.png",
              firmware:["44.07.33.32"], hardware:[], conflicts:[],
              payload_sha256:$dpl, requires_reboot:false, settings_schema:[],
              example:false, url:"https://mock.local/demo_pkg-1.0.0.tar.gz",
              sha256:"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
            },
            {
              id:"mismatch_name", name:"Different Name", author:"Test Author", description:"Test package description",
              version:"1.0.0", category:"utility", icon:"payload/icon.png",
              firmware:["44.07.33.32"], hardware:["vp2"], conflicts:[],
              payload_sha256:$dpl, requires_reboot:true, settings_schema:$dschema,
              example:false, url:"https://mock.local/demo_pkg-1.0.0.tar.gz", sha256:$darc
            }
          ]
        }' > "$FIXTURES/index.json"
}

write_index "1.0.0" "https://mock.local/demo_pkg-1.0.0.tar.gz" "$ARC_V1" "$PL_V1" "$SCHEMA_V1"

echo "=== 1. Lifecycle tests ==="
sh "$PKG_SCRIPT" sync >/dev/null
ok "sync succeeded"
pkg() { sh "$PKG_SCRIPT" "$@"; }
state=$RUN/state.json
demo=$ROOT/packages/demo_pkg
catalog=$FIXTURES/index.json
cp "$catalog" "$TEST_TMP/original"
for mutation in '.schema_version=2' '.packages += [.packages[0]]'; do
    jq "$mutation" "$TEST_TMP/original" > "$catalog"
    assert_fail "reject $mutation" pkg sync
done
cp "$TEST_TMP/original" "$catalog"
openssl genrsa -out "$TEST_TMP/key" 2048 2>/dev/null
openssl rsa -in "$TEST_TMP/key" -pubout -out "$ROOT/etc/publisher.pub" 2>/dev/null
openssl dgst -sha256 -sign "$TEST_TMP/key" -out "$catalog.sig" "$catalog"
pkg sync >/dev/null
ok "accept signed catalog"
printf ' ' >> "$catalog"
assert_fail "reject tampered catalog" pkg sync
rm "$catalog.sig"
assert_fail "reject missing signature" pkg sync
mv "$ROOT/cache/sources/official.json" "$TEST_TMP/trusted"
assert_fail "reject missing signature without a prior source cache" pkg sync
mv "$TEST_TMP/trusted" "$ROOT/cache/sources/official.json"
rm "$ROOT/etc/publisher.pub"
pkg snapshot | jq -e '.rescue.backup_available == false and (.heartbeat_ts | type == "number" and floor == .)
    and .catalog[0].compatible and .catalog[0].compat_reason == "" and
    (.catalog[] | select(.id=="bad_hw") | .compatible == false and .compat_reason=="Incompatible hardware")' >/dev/null
ok "initial backup availability, heartbeat and compatibility"
pkg backup >/dev/null
pkg snapshot | jq -e '.rescue.backup_available' >/dev/null
ok "manual backup available"

sh "$PKG_SCRIPT" install demo_pkg >/dev/null
ok "install demo_pkg succeeded"

[ -e "$ROOT/packages/demo_pkg/DISABLED" ] || fail_test "installed package should start disabled"
ok "installed package starts disabled"
assert_eq "$(ls -ld "$demo" | cut -c1-10)" drwxr-xr-x "package directory mode 0755"
pkg set-config-json demo_pkg '{"level":60}' >/dev/null
[ ! -e "$TEST_TMP/applied.json" ] && [ "$(jq .level "$ROOT/config/demo_pkg.json")" = 60 ] || fail_test "disabled settings"
ok "disabled settings saved without apply"

sh "$PKG_SCRIPT" enable demo_pkg >/dev/null
ok "enable demo_pkg succeeded"
[ ! -e "$ROOT/packages/demo_pkg/DISABLED" ] || fail_test "enabled package should not have DISABLED"
[ -s "$ROOT/packages/demo_pkg/REBOOT_PENDING" ] || fail_test "requires_reboot package should have non-empty REBOOT_PENDING"
ok "REBOOT_PENDING written with boot ID"

ok "apply received a read-only config copy"
rm "$demo/REBOOT_PENDING"
# Valid set-config-json
sh "$PKG_SCRIPT" set-config-json demo_pkg '{"level":75,"mode":"slow"}' >/dev/null
assert_eq "$(jq -r '.level' "$ROOT/config/demo_pkg.json")" "75" "set-config-json updates slider"
assert_eq "$(jq -r '.mode' "$ROOT/config/demo_pkg.json")" "slow" "set-config-json updates select"
assert_eq "$(jq -r '.level' "$TEST_TMP/applied.json")" "75" "apply.sh received updated config"

[ -s "$demo/REBOOT_PENDING" ] || fail_test "active config reboot"
ok "active config marks reboot"
# Invalid set-config-json
assert_fail "reject unknown key" sh "$PKG_SCRIPT" set-config-json demo_pkg '{"unknown_key":1}'
assert_fail "reject bad type" sh "$PKG_SCRIPT" set-config-json demo_pkg '{"enabled_opt":"yes"}'
assert_fail "reject bad slider step" sh "$PKG_SCRIPT" set-config-json demo_pkg '{"level":53}'

# Rollback on failing apply.sh
: > "$TEST_TMP/fail_apply"
assert_fail "set-config-json fails when apply.sh fails" sh "$PKG_SCRIPT" set-config-json demo_pkg '{"level":90}'
rm -f "$TEST_TMP/fail_apply"
assert_eq "$(jq -r '.level' "$ROOT/config/demo_pkg.json")" "75" "set-config-json rolled back config on apply.sh failure"

assert_eq "$(cat "$demo/QUARANTINED")" config-rollback-failed "failed reapply quarantines"
for cmd in enable apply update; do
    msg=$(pkg "$cmd" demo_pkg 2>&1 || :)
    assert_eq "$msg" "Package is quarantined; disable or uninstall to recover." "quarantine blocks $cmd"
done
pkg snapshot | jq -e '.installed[0].quarantined and .catalog[0].quarantined and (.catalog[0].compatible == false)' >/dev/null
ok "quarantine exposed in both lists"
rm "$demo/DISABLED" "$TEST_TMP/applied.json" "$demo/REBOOT_PENDING"
pkg boot-init >/dev/null 2>&1
[ ! -e "$TEST_TMP/applied.json" ] || fail_test "boot applied quarantined package"
ok "boot skips quarantine independently of disabled marker"
pkg disable demo_pkg >/dev/null
[ ! -e "$demo/QUARANTINED" ] && [ -s "$demo/REBOOT_PENDING" ] || fail_test "disable recovery"
ok "disable clears quarantine and marks reboot"
pkg enable demo_pkg >/dev/null

# Snapshot checks (rescue.available & file:// icon rewrite)
mkdir -p "$ROOT/system"
printf '#!/bin/sh\nexit 0\n' > "$ROOT/system/nactopus-rescue.sh"
chmod +x "$ROOT/system/nactopus-rescue.sh"
SNAP=$(sh "$PKG_SCRIPT" snapshot)
assert_eq "$(printf '%s' "$SNAP" | jq -r '.rescue.available')" "true" "snapshot rescue.available is true when nactopus-rescue.sh is executable"
assert_eq "$(printf '%s' "$SNAP" | jq -r '.installed[0].icon')" "file://$ROOT/packages/demo_pkg/payload/icon.png" "snapshot rewrites installed icon to file://"
assert_eq "$(printf '%s' "$SNAP" | jq -r '.catalog[] | select(.id=="demo_pkg") | .icon')" "file://$ROOT/packages/demo_pkg/payload/icon.png" "snapshot rewrites enriched catalog icon to file://"

# Update (preserves user config, merges new default)
write_index "1.1.0" "https://mock.local/demo_pkg-1.1.0.tar.gz" "$ARC_V2" "$PL_V2" "$SCHEMA_V2"
sh "$PKG_SCRIPT" sync >/dev/null
# The new config has new_flag, the old one does not. Fail only the new apply.
cp "$ROOT/config/demo_pkg.json" "$TEST_TMP/old-config"
touch "$TEST_TMP/fail_new"
assert_fail "failed re-enable rolls update back" pkg update demo_pkg
rm "$TEST_TMP/fail_new"
cmp "$TEST_TMP/old-config" "$ROOT/config/demo_pkg.json"
[ ! -e "$demo/DISABLED" ] || fail_test "rollback did not restore enabled state"
assert_eq "$(jq -r .version "$demo/manifest.json")" 1.0.0 "rollback restores package and settings"
sh "$PKG_SCRIPT" update demo_pkg >/dev/null
ok "update demo_pkg to 1.1.0 succeeded"
assert_eq "$(jq -r '.level' "$ROOT/config/demo_pkg.json")" "75" "update preserves user config value"
assert_eq "$(jq -r '.new_flag' "$ROOT/config/demo_pkg.json")" "false" "update merges new default key"

# Conflict check while demo_pkg is installed
assert_fail "reject conflicting package" sh "$PKG_SCRIPT" install conflict_pkg

# Disable & Uninstall
sh "$PKG_SCRIPT" disable demo_pkg >/dev/null
[ -e "$ROOT/packages/demo_pkg/DISABLED" ] || fail_test "disable should create DISABLED"
ok "disable demo_pkg succeeded"
sh "$PKG_SCRIPT" uninstall demo_pkg >/dev/null
[ ! -d "$ROOT/packages/demo_pkg" ] || fail_test "uninstall should remove package dir"
ok "uninstall demo_pkg succeeded"

echo "=== 2. Security rejection tests ==="
assert_fail "reject example:true" sh "$PKG_SCRIPT" install example_pkg
assert_fail "reject wrong firmware" sh "$PKG_SCRIPT" install bad_fw
assert_fail "reject missing hardware tag" sh "$PKG_SCRIPT" install bad_hw
assert_fail "reject archive sha256 mismatch" sh "$PKG_SCRIPT" install bad_arc_sha
assert_fail "reject manifest name mismatch" sh "$PKG_SCRIPT" install mismatch_name
assert_fail "reject oversized expanded archive" env NACTOPUS_MAX_ARCHIVE_BYTES=4096 sh "$PKG_SCRIPT" install big_pkg

# Payload sha256 mismatch, traversal, and symlink archives
build_bad_archive() {
    _kind=$1
    _id="bad_$_kind"
    _tgz="$FIXTURES/$_id.tar.gz"
    _stage="$TEST_TMP/stage-$_id"
    rm -rf "$_stage"
    mkdir -p "$_stage/payload"
    printf 'PNG\n' > "$_stage/payload/icon.png"
    _pl_sha=$(compute_payload_hash "$_stage")
    if [ "$_kind" = "payload" ]; then
        _pl_sha="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    fi
    jq -n --arg id "$_id" --arg sha "$_pl_sha" '{
        id:$id, name:"Bad", author:"Test", description:"Bad", version:"1.0.0",
        category:"utility", icon:"payload/icon.png", firmware:["44.07.33.32"],
        hardware:[], conflicts:[], sha256:$sha, requires_reboot:false, settings_schema:[]
    }' > "$_stage/manifest.json"
    for _h in install.sh enable.sh apply.sh disable.sh uninstall.sh; do
        printf '#!/bin/sh\nexit 0\n' > "$_stage/$_h"
    done
    if [ "$_kind" = hardlink ] || [ "$_kind" = extra ]; then
        if [ "$_kind" = hardlink ]; then
            rm "$_stage/enable.sh"
            ln "$_stage/install.sh" "$_stage/enable.sh"
        else
            touch "$_stage/QUARANTINED"
        fi
        (cd "$_stage" && tar -czf "$_tgz" *)
    elif [ "$_kind" = "symlink" ]; then
        ln -s /etc/passwd "$_stage/payload/link.txt"
        (cd "$_stage" && tar -czf "$_tgz" manifest.json install.sh enable.sh apply.sh disable.sh uninstall.sh payload)
    elif [ "$_kind" = "traversal" ]; then
        python3 - "$_tgz" "$_stage" <<'PY'
import sys, tarfile, os
tgz, stage = sys.argv[1], sys.argv[2]
with tarfile.open(tgz, "w:gz") as tf:
    tf.add(os.path.join(stage, "manifest.json"), arcname="manifest.json")
    tf.add(os.path.join(stage, "payload/icon.png"), arcname="../escape.txt")
PY
    else
        (cd "$_stage" && tar -czf "$_tgz" manifest.json install.sh enable.sh apply.sh disable.sh uninstall.sh payload)
    fi
    _arc_sha=$(sha256_of "$_tgz")
    jq --arg id "$_id" --arg url "https://mock.local/$_id.tar.gz" --arg arc "$_arc_sha" --arg pl "$_pl_sha" '
        .packages += [{
            id:$id, name:"Bad", author:"Test", description:"Bad", version:"1.0.0",
            category:"utility", icon:"payload/icon.png", firmware:["44.07.33.32"],
            hardware:[], conflicts:[], payload_sha256:$pl, requires_reboot:false,
            settings_schema:[], example:false, url:$url, sha256:$arc
        }]
    ' "$FIXTURES/index.json" > "$FIXTURES/index.json.new"
    mv -f "$FIXTURES/index.json.new" "$FIXTURES/index.json"
}

build_bad_archive hardlink
build_bad_archive extra
build_bad_archive payload
build_bad_archive symlink
build_bad_archive traversal
sh "$PKG_SCRIPT" sync >/dev/null
assert_fail "reject hardlink" pkg install bad_hardlink
assert_fail "reject extra root file" pkg install bad_extra
assert_fail "reject payload sha256 mismatch" sh "$PKG_SCRIPT" install bad_payload
assert_fail "reject symlink entry" sh "$PKG_SCRIPT" install bad_symlink
assert_fail "reject ../ traversal" sh "$PKG_SCRIPT" install bad_traversal

# Hung hook timeout
sh "$PKG_SCRIPT" install hung_pkg >/dev/null
assert_fail "hung hook times out with NACTOPUS_HOOK_TIMEOUT=2" env NACTOPUS_HOOK_TIMEOUT=2 sh "$PKG_SCRIPT" enable hung_pkg
if kill -0 "$(cat "$RUN/hung-child")" 2>/dev/null; then fail_test "hook descendant survived"; fi
ok "timeout terminates hook descendant"
sh "$PKG_SCRIPT" uninstall hung_pkg >/dev/null

echo "=== 3. boot-init tests ==="
mkdir -p "$ROOT/run/nactopus"
printf 'boot-1\n' > "$ROOT/run/nactopus/boot-id"
sh "$PKG_SCRIPT" install demo_pkg >/dev/null
sh "$PKG_SCRIPT" enable demo_pkg >/dev/null
[ -e "$ROOT/packages/demo_pkg/REBOOT_PENDING" ] || fail_test "REBOOT_PENDING should exist"

# Same boot ID: REBOOT_PENDING persists
rm -f "$RUN/boot-applied"
sh "$PKG_SCRIPT" boot-init >/dev/null
[ -e "$ROOT/packages/demo_pkg/REBOOT_PENDING" ] || fail_test "REBOOT_PENDING should persist on same boot ID"
ok "REBOOT_PENDING persists on same boot ID"

# New boot ID: REBOOT_PENDING clears
printf 'boot-2\n' > "$ROOT/run/nactopus/boot-id"
rm -f "$RUN/boot-applied"
sh "$PKG_SCRIPT" boot-init >/dev/null
[ ! -e "$ROOT/packages/demo_pkg/REBOOT_PENDING" ] || fail_test "REBOOT_PENDING should clear on new boot ID"
ok "REBOOT_PENDING clears on new boot ID"

# tweaks-disabled suppresses boot apply.sh
rm -f "$RUN/boot-applied" "$TEST_TMP/applied.json"
: > "$ROOT/state/tweaks-disabled"
sh "$PKG_SCRIPT" boot-init >/dev/null
[ ! -e "$TEST_TMP/applied.json" ] || fail_test "tweaks-disabled should suppress boot apply.sh"
rm -f "$ROOT/state/tweaks-disabled"
ok "tweaks-disabled suppresses boot apply.sh"

# Failing boot apply.sh quarantines package and continues to next package
sh "$PKG_SCRIPT" install conflict_pkg >/dev/null 2>&1 || :
# Create a second independent package good_pkg
read -r ARC_GOOD PL_GOOD <<EOF
$(build_pkg "$FIXTURES/good_pkg-1.0.0.tar.gz" "good_pkg" "Good Pkg" "1.0.0" "44.07.33.32" '[]' '[]' false '[]' 'echo good > "'"$TEST_TMP"'/good_applied"')
EOF
jq --arg arc "$ARC_GOOD" --arg pl "$PL_GOOD" '
    .packages += [{
        id:"good_pkg", name:"Good Pkg", author:"Test Author", description:"Test package description",
        version:"1.0.0", category:"utility", icon:"payload/icon.png", firmware:["44.07.33.32"],
        hardware:[], conflicts:[], payload_sha256:$pl, requires_reboot:false,
        settings_schema:[], example:false, url:"https://mock.local/good_pkg-1.0.0.tar.gz", sha256:$arc
    }]
' "$FIXTURES/index.json" > "$FIXTURES/index.json.new"
mv -f "$FIXTURES/index.json.new" "$FIXTURES/index.json"
sh "$PKG_SCRIPT" sync >/dev/null
sh "$PKG_SCRIPT" install good_pkg >/dev/null
sh "$PKG_SCRIPT" enable good_pkg >/dev/null

rm -f "$RUN/boot-applied" "$TEST_TMP/good_applied"
: > "$TEST_TMP/fail_apply"
sh "$PKG_SCRIPT" boot-init >/dev/null
rm -f "$TEST_TMP/fail_apply"
[ -e "$ROOT/packages/demo_pkg/DISABLED" ] || fail_test "failing boot pkg should be DISABLED"
[ -e "$ROOT/packages/demo_pkg/QUARANTINED" ] || fail_test "failing boot pkg should be QUARANTINED"
[ -f "$TEST_TMP/good_applied" ] || fail_test "boot-init should continue to next package after quarantine"
ok "boot-init quarantines failing package and continues to remaining packages"

echo "=== 4. nactopusd.sh IPC tests ==="
# Create stale worker.lock with dead PID
mkdir -p "$RUN/worker.lock"
printf '999999\n' > "$RUN/worker.lock/pid"

printf 'NACTOPUS_HARDWARE=test_tag\nNACTOPUS_FIRMWARE=wrong\nNACTOPUS_PKG=/missing\nNACTOPUS_JQ=/missing\n' >> "$ROOT/etc/nactopus.conf"
unset NACTOPUS_HARDWARE
MOCK_CURL_DELAY=2 sh "$DAEMON_SCRIPT" >"$TEST_TMP/daemon.out" 2>"$TEST_TMP/daemon.err" &
DAEMON_PID=$!

# Wait for state.json
_w=0
while [ ! -f "$RUN/state.json" ] && [ "$_w" -lt 15 ]; do
    sleep 1
    _w=$((_w + 1))
done
[ -f "$RUN/state.json" ] || fail_test "nactopusd.sh did not publish state.json after stale lock recovery"
ok "stale worker.lock recovered and state.json published"

jq -e '.device.hardware==["test_tag"] and .device.firmware=="44.07.33.32" and (.heartbeat_ts|floor==.)' "$state" >/dev/null
ok "daemon config allowlist and environment precedence"
# Check state.json mode 0644
_mode=$(stat -f '%Lp' "$RUN/state.json" 2>/dev/null || stat -c '%a' "$RUN/state.json")
assert_eq "$_mode" "644" "state.json has mode 0644"

# Check $RUN/broken exists and is writable
[ -f "$RUN/broken" ] && [ -w "$RUN/broken" ] || fail_test "\$RUN/broken should exist and be writable"
ok "\$RUN/broken created writable"

# Trigger sync (takes 2s due to MOCK_CURL_DELAY=2) and observe busy:true then busy:false
printf '{"id":"req-sync-1","action":"sync"}\n' > "$RUN/req"
_saw_busy=false
_w=0
while [ "$_w" -lt 40 ]; do
    if [ -f "$RUN/state.json" ]; then
        _b=$(jq -r '.busy' "$RUN/state.json" 2>/dev/null || echo "")
        _lid=$(jq -r '.last_request.id' "$RUN/state.json" 2>/dev/null || echo "")
        if [ "$_b" = "true" ] && [ "$_lid" = "req-sync-1" ]; then
            _saw_busy=true
        fi
        if [ "$_b" = "false" ] && [ "$_lid" = "req-sync-1" ]; then
            break
        fi
    fi
    sleep 0.2 2>/dev/null || sleep 1
    _w=$((_w + 1))
done
jq -e '.last_request.ok' "$state" >/dev/null || jq .last_request "$state" >&2
assert_eq "$_saw_busy" "true" "state.json reports busy:true during sync"
assert_eq "$(jq -r '.busy' "$RUN/state.json")" "false" "state.json reports busy:false after sync"
assert_eq "$(jq -r '.last_request.ok' "$RUN/state.json")" "true" "sync request succeeded"

# Request ID deduplication: resend same id with invalid action; should be skipped and keep ok:true
printf '{"id":"req-sync-1","action":"nonexistent_action"}\n' > "$RUN/req"
sleep 2
assert_eq "$(jq -r '.last_request.action' "$RUN/state.json")" "sync" "duplicate request ID deduplicated"
assert_eq "$(jq -r '.last_request.ok' "$RUN/state.json")" "true" "deduplicated request preserved previous result"

# Oversized request (>16384 bytes)
python3 -c 'print("{\"id\":\"big\",\"action\":\"status\",\"pad\":\"" + "a"*17000 + "\"}")' > "$RUN/req"
sleep 2
assert_eq "$(jq -r '.last_request.ok' "$RUN/state.json")" "false" "oversized request rejected"
assert_eq "$(jq -r '.last_request.error' "$RUN/state.json")" "Request too large." "oversized request error message"

wait_state() {
    for tick in 1 2 3 4 5 6 7 8 9 10; do
        if jq -e "$1" "$state" >/dev/null; then return; fi
        sleep 1
    done
    cat "$state" >&2
    fail_test "$2"
}
printf '{}{}' > "$RUN/req"
wait_state '.last_request.error=="Malformed JSON request."' "multiple objects"
ok "reject concatenated objects"
printf '{"id":"partial",' > "$RUN/req"
for tick in $(seq 1 40); do
    grep -q partial "$RUN/worker.lock/request" 2>/dev/null && break
    sleep 0.1
done
grep -q partial "$RUN/req" || fail_test "partial request cleared early"
printf '"action":"create_backup"}' >> "$RUN/req"
wait_state '.busy==false and .last_request.id=="partial" and .last_request.ok and .rescue.backup_available' "backup IPC"
ok "one tick tolerance and create_backup"
printf '{"id":"settings","action":"set_config","package":"demo_pkg","values":{"level":85}}' > "$RUN/req"
wait_state '.busy==false and .last_request.id=="settings" and .last_request.ok' "settings IPC"
assert_eq "$(jq .level "$ROOT/config/demo_pkg.json")" 85 "set_config IPC"
before=$(jq .heartbeat_ts "$state")
wait_state ".heartbeat_ts > $before" "idle heartbeat"
ok "idle heartbeat refresh"

echo "=== 5. Multi-repo tests ==="
pkg sources | jq -e 'length==1 and .[0].id=="official" and .[0].official and .[0].verified==true and .[0].url=="https://mock.local/index.json"' >/dev/null
ok "seeded official source honors override"
github=https://github.com/alice/nac-repo
raw=https://raw.githubusercontent.com/alice/nac-repo/main/index.json
jq '.repo={name:"Alice",description:"Community"} |
    .packages |= map(select(.id=="good_pkg" or .id=="big_pkg")) |
    (.packages[]|select(.id=="good_pkg")).version="9.0.0"' "$catalog" > "$FIXTURES/alice.json"
assert_fail "reject unavailable source" pkg source-add https://mock.local/missing
assert_fail "reject HTTP source" pkg source-add http://mock.local/index.json
assert_fail "protect official source" pkg source-remove official
mkdir -p "$ROOT/etc/keys"
openssl rsa -in "$TEST_TMP/key" -pubout -out "$ROOT/etc/keys/alice_nac_repo.pub" 2>/dev/null
assert_fail "require configured third-party signature" pkg source-add "$github"
openssl dgst -sha256 -sign "$TEST_TMP/key" -out "$FIXTURES/alice.json.sig" "$FIXTURES/alice.json"
added=$(pkg source-add "$github")
rm "$ROOT/etc/keys/alice_nac_repo.pub"
ok "accept signed third-party source"
sid=$(printf '%s' "$added" | jq -r .source_id)
assert_eq "$(printf '%s' "$added" | jq -r .url)" "$raw" "expand GitHub shorthand"
assert_eq "$(printf '%s' "$added" | jq -r .name)" Alice "adopt repository name"
assert_fail "reject duplicate URL" pkg source-add "$raw"
pkg source-disable "$sid" >/dev/null
pkg snapshot | jq -e '(.sources|length)==2 and .sources[0].verified==true and .sources[1].verified==false and .sources[1].status=="disabled" and all(.catalog[];.official and .verified==true)' >/dev/null
assert_fail "disabled source cannot install" pkg install big_pkg "$sid"
pkg source-enable "$sid" >/dev/null
pkg snapshot | jq -e 'any(.catalog[];.source_name=="Alice")' >/dev/null
ok "enable restores catalog"
mv "$FIXTURES/alice.json" "$TEST_TMP/offline"
pkg sync >/dev/null 2>&1
pkg snapshot | jq -e '.online and .sources[0].status=="synced" and .sources[1].status=="stale" and .sources[1].package_count==2 and .sources[1].description=="Community"' >/dev/null
ok "partial offline sync retains stale source"
mv "$TEST_TMP/offline" "$FIXTURES/alice.json"
pkg install big_pkg "$sid" >/dev/null
assert_eq "$(jq -r .source_id "$ROOT/packages/big_pkg/metadata.json")" "$sid" "record third-party origin"
pkg snapshot | jq -e --arg sid "$sid" '
    any(.installed[];.id=="big_pkg" and .source_id==$sid and .official==false) and
    any(.installed[];.id=="good_pkg" and .official and .update_available==false) and
    ([.catalog[]|select(.id=="good_pkg")|.installed]==[true,false]) and
    ([.catalog[]|select(.id=="big_pkg")|.installed]==[false,true])' >/dev/null
ok "snapshot matches installed packages and updates by source"
assert_eq "$(pkg update good_pkg 2>&1 || :)" "Package is already at the latest version." "ignore newer third-party package"
pkg source-remove "$sid" >/dev/null
assert_fail "removed source blocks update" pkg update big_pkg
collision=$(pkg source-add https://github.com/alice/nac_repo | jq -r .source_id)
assert_eq "$collision" "${sid}_2" "removed source ID remains bound to installed package origin"
pkg source-remove "$collision" >/dev/null
for action in source_add source_disable source_enable source_remove; do
    jq -n --arg a "$action" --arg sid "$sid" --arg u "$github" '{id:$a,action:$a,source_id:$sid,url:$u,name:"IPC Alice"}' > "$RUN/req"
    wait_state ".busy==false and .last_request.id==\"$action\" and .last_request.ok" "$action IPC"
    case $action in
        source_add) jq -e '.sources[1].name=="IPC Alice"' "$state" >/dev/null ;;
        source_disable) jq -e '.sources[1].enabled==false' "$state" >/dev/null ;;
        source_enable) jq -e '.sources[1].enabled' "$state" >/dev/null ;;
        source_remove) jq -e '(.sources|length)==1' "$state" >/dev/null ;;
    esac
    ok "$action IPC"
done

printf '\nALL TESTS PASSED (%d assertions)\n' "$PASS"
