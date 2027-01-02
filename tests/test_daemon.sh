#!/bin/sh
# Automated test suite for Nactopus daemon (nactopusd.sh & nactopus-pkg.sh).
set -eu

REPO_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
PKG_SCRIPT="$REPO_DIR/daemon/nactopus-pkg.sh"
DAEMON_SCRIPT="$REPO_DIR/daemon/nactopusd.sh"

TEST_TMP=$(mktemp -d "${TMPDIR:-/tmp}/nactopus-test.XXXXXX")
DAEMON_PID=""

cleanup() {
    # Never leave a gated mock fetch behind on a failing assertion.
    : > "$TEST_TMP/sync-gate.release" 2>/dev/null || :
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
mkdir -p "$ROOT/bin" "$ROOT/etc" "$ROOT/daemon" "$ROOT/ui" "$RUN" "$FIXTURES"

cp "$REPO_DIR/etc/nactopus.conf" "$ROOT/etc/nactopus.conf"
cp "$REPO_DIR/VERSION" "$ROOT/VERSION"
mkdir -p "$ROOT/etc/keys"
openssl genrsa -out "$TEST_TMP/key" 2048 2>/dev/null
openssl rsa -in "$TEST_TMP/key" -pubout -out "$ROOT/etc/keys/official.pub" 2>/dev/null
openssl rsa -in "$TEST_TMP/key" -pubout -out "$FIXTURES/publisher.pub" 2>/dev/null
REPO_VERSION=$(tr -d '\r\n' < "$REPO_DIR/VERSION")
cp "$REPO_DIR/daemon/nactopusd.sh" "$ROOT/daemon/nactopusd.sh"
cp "$REPO_DIR/daemon/nactopus-pkg.sh" "$ROOT/daemon/nactopus-pkg.sh"
chmod 755 "$ROOT/daemon/nactopusd.sh" "$ROOT/daemon/nactopus-pkg.sh"
printf '// old ui\n' > "$ROOT/ui/app.qml"

# Mock curl: maps fixtures, mirrors curl -D/-w status handling, and returns
# realistic HTTP 404 responses for missing assets.
cat > "$ROOT/bin/curl" <<EOF
#!/bin/sh
set +e
_out=""; _url=""; _hdr=""; _wout=""; _fail=0
while [ \$# -gt 0 ]; do
    case \$1 in
        -o) _out=\$2; shift 2 ;;
        -D) _hdr=\$2; shift 2 ;;
        -w) _wout=\$2; shift 2 ;;
        --max-filesize|--connect-timeout|--max-time|--proto|--proto-redir|--cacert|--max-redirs) shift 2 ;;
        https://*) _url=\$1; shift ;;
        -*f*) _fail=1; shift ;;
        *) shift ;;
    esac
done
[ -n "\$_out" ] && [ -n "\$_url" ] || exit 1
_rel=\${_url#https://mock.local/}
case \$_url in
    https://raw.githubusercontent.com/alice/nac-repo/main/index.json|https://raw.githubusercontent.com/alice/nac_repo/main/index.json) _rel=alice.json ;;
    https://raw.githubusercontent.com/alice/nac-repo/main/index.json.sig|https://raw.githubusercontent.com/alice/nac_repo/main/index.json.sig) _rel=alice.json.sig ;;
    https://github.com/alice/nac-repo/releases/latest/download/nactopus.json|https://github.com/alice/nac_repo/releases/latest/download/nactopus.json) _rel=alice.json ;;
    https://github.com/alice/nac-repo/releases/latest/download/nactopus.json.sig|https://github.com/alice/nac_repo/releases/latest/download/nactopus.json.sig) _rel=alice.json.sig ;;
    https://github.com/alice/nac-repo/releases/latest/download/publisher.pub|https://github.com/alice/nac_repo/releases/latest/download/publisher.pub) _rel=publisher.pub ;;
    https://github.com/rootedetc/Nactopus/releases/latest/download/nactopus-release.json) _rel=nactopus-release.json ;;
    https://github.com/rootedetc/Nactopus/releases/latest/download/nactopus-release.json.sig) _rel=nactopus-release.json.sig ;;
esac
if [ -n "\${MOCK_CURL_LOG:-}" ]; then
    printf '%s\n' "\$_url" >> "\$MOCK_CURL_LOG"
fi
_status=404
if [ -f "$FIXTURES/\$_rel" ]; then _status=200; fi
[ -n "\$_hdr" ] && printf 'HTTP/1.1 %s X\r\n\r\n' "\$_status" > "\$_hdr"
[ -n "\$_wout" ] && printf '%s' "\$_status"
if [ "\$_status" = 200 ]; then
    if [ -n "\${MOCK_CURL_GATE:-}" ]; then
        if ! jq -e '.busy == true and .last_request.id == "req-sync-1"' "\$NACTOPUS_RUN/state.json" >/dev/null 2>&1; then
            : > "\${MOCK_CURL_GATE}.early"
        fi
        : > "\${MOCK_CURL_GATE}.started"
        while [ ! -f "\${MOCK_CURL_GATE}.release" ]; do
            sleep 0.1 2>/dev/null || sleep 1
        done
    fi
    if [ -n "\${MOCK_CURL_DELAY:-}" ]; then sleep "\$MOCK_CURL_DELAY"; fi
    cp "$FIXTURES/\$_rel" "\$_out"
    exit 0
fi
[ "\$_fail" = 1 ] && exit 22
exit 0
EOF
chmod +x "$ROOT/bin/curl"

sign_official() {
    openssl dgst -sha256 -sign "$TEST_TMP/key" -out "$FIXTURES/index.json.sig" "$FIXTURES/index.json" 2>/dev/null
}

export NACTOPUS_ROOT="$ROOT"
export NACTOPUS_RUN="$RUN"
export NACTOPUS_PKG="$PKG_SCRIPT"
export NACTOPUS_FIRMWARE="44.07.33.32"
export NACTOPUS_HARDWARE="vp2"
export NACTOPUS_WAVE="Wave 4"
export NACTOPUS_INDEX_URL="https://mock.local/index.json"
export NACTOPUS_SELF_UPDATE_URL="https://mock.local/nactopus-release.json"
export NACTOPUS_BOOT_UPDATE_CHECK=0
export NACTOPUS_NO_REEXEC=1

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
sign_official
# Built-in Nactopus self-update release manifest fixture (not a package catalog).
jq -n '{schema_version:1,version:"0.1.0",firmware:["44.07.33.32"],
    url:"https://mock.local/nactopus-old.tar.gz",
    sha256:"dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd",
    changelog:"Fixture release",requires_reboot:false}' > "$FIXTURES/nactopus-release.json"

echo "=== 0. BusyBox shell compatibility regression tests ==="
# BusyBox 1.21.1 ash on NAC Wave 4 lacks the `command` builtin.
if grep -n 'command -v' "$REPO_DIR/daemon/"*.sh "$REPO_DIR/system/"*.sh >/dev/null 2>&1; then
    fail_test "runtime scripts still reference command -v"
else
    ok "runtime daemon/system scripts contain zero command -v references"
fi

FCBIN="$TEST_TMP/fcbin"
FCLOCAL="$TEST_TMP/localbin"
FCSPACE="$TEST_TMP/my bin"
mkdir -p "$FCBIN" "$FCLOCAL" "$FCSPACE"
printf '#!/bin/sh\nexit 0\n' > "$FCBIN/fctool"
printf '#!/bin/sh\nexit 0\n' > "$FCLOCAL/localonly"
printf '#!/bin/sh\nexit 0\n' > "$FCSPACE/fctool"
printf '#!/bin/sh\nexit 0\n' > "$FCBIN/notexec"
chmod +x "$FCBIN/fctool" "$FCLOCAL/localonly" "$FCSPACE/fctool"
chmod 644 "$FCBIN/notexec"

cat > "$TEST_TMP/find_cmd_driver_body.sh" <<'EOF'
set -eu
_fc_tmp=$1

# Shadow the command builtin in case a helper tries to use it.
command() {
    printf 'find_cmd invoked the command builtin\n' >&2
    return 127
}

# Standard PATH lookup and has_cmd
PATH="$_fc_tmp/fcbin:/usr/bin:/bin"; export PATH
_before_pwd=$(pwd)
_out=$(find_cmd fctool)
[ "$_out" = "$_fc_tmp/fcbin/fctool" ] || { printf 'unexpected lookup: %s\n' "$_out" >&2; exit 1; }
[ "$(pwd)" = "$_before_pwd" ] || { printf 'find_cmd changed cwd\n' >&2; exit 1; }
has_cmd fctool || { printf 'has_cmd rejected executable\n' >&2; exit 1; }

# Missing command and non-executable file
if find_cmd missing_tool >/dev/null 2>&1; then printf 'found missing command\n' >&2; exit 1; fi
if has_cmd missing_tool; then printf 'has_cmd accepted missing command\n' >&2; exit 1; fi
if find_cmd notexec >/dev/null 2>&1; then printf 'accepted non-executable\n' >&2; exit 1; fi

# Explicit path with slash
_out=$(find_cmd "$_fc_tmp/fcbin/fctool")
[ "$_out" = "$_fc_tmp/fcbin/fctool" ] || { printf 'bad explicit lookup: %s\n' "$_out" >&2; exit 1; }
if find_cmd "$_fc_tmp/fcbin/notexec" >/dev/null 2>&1; then printf 'accepted non-executable explicit path\n' >&2; exit 1; fi

# Empty PATH segments mean current directory (leading, trailing, middle, empty PATH)
cd "$_fc_tmp/localbin"
PATH=:/usr/bin:/usr/local/bin; export PATH
[ "$(find_cmd localonly)" = "./localonly" ] || { printf 'leading empty PATH failed\n' >&2; exit 1; }
PATH=/nonexistent:; export PATH
[ "$(find_cmd localonly)" = "./localonly" ] || { printf 'trailing empty PATH failed\n' >&2; exit 1; }
PATH=/nonexistent::/nonexistent2; export PATH
[ "$(find_cmd localonly)" = "./localonly" ] || { printf 'middle empty PATH failed\n' >&2; exit 1; }
PATH=; export PATH
[ "$(find_cmd localonly)" = "./localonly" ] || { printf 'empty PATH failed\n' >&2; exit 1; }

# PATH entries containing spaces
PATH="$_fc_tmp/my bin"; export PATH
[ "$(find_cmd fctool)" = "$_fc_tmp/my bin/fctool" ] || { printf 'space PATH failed\n' >&2; exit 1; }

PATH="$_fc_tmp/fcbin:/usr/bin:/bin"; export PATH
# Caller without set -f keeps globbing enabled after find_cmd
set +f
find_cmd fctool >/dev/null
case $- in *f*) printf 'find_cmd left globbing disabled\n' >&2; exit 1 ;; esac

# Caller with set -f keeps globbing disabled after find_cmd/has_cmd (nactopusd.sh uses set -f)
set -f
find_cmd fctool >/dev/null
case $- in *f*) ;; *) printf 'find_cmd re-enabled globbing\n' >&2; exit 1 ;; esac
if has_cmd missing_tool; then printf 'has_cmd accepted missing command under set -f\n' >&2; exit 1; fi
case $- in *f*) ;; *) printf 'has_cmd re-enabled globbing\n' >&2; exit 1 ;; esac
set +f

# Unset IFS is safe under set -u and remains unset after both helpers
unset IFS
find_cmd fctool >/dev/null
[ "${IFS+x}" != x ] || { printf 'find_cmd set a previously unset IFS\n' >&2; exit 1; }
if has_cmd missing_tool; then printf 'has_cmd accepted missing command with unset IFS\n' >&2; exit 1; fi
[ "${IFS+x}" != x ] || { printf 'has_cmd set a previously unset IFS\n' >&2; exit 1; }

# IFS restored
IFS=:
find_cmd fctool >/dev/null
[ "$IFS" = ':' ] || { printf 'IFS not restored\n' >&2; exit 1; }
EOF

for _script in "$PKG_SCRIPT" "$DAEMON_SCRIPT" "$REPO_DIR/system/overlay.sh"; do
    _driver="$TEST_TMP/find_cmd_driver.sh"
    {
        sed -n '/^find_cmd() {/,/^}/p' "$_script"
        sed -n '/^has_cmd() {/,/^}/p' "$_script"
        cat "$TEST_TMP/find_cmd_driver_body.sh"
    } > "$_driver"
    if [ ! -s "$_driver" ] || ! grep -q '^find_cmd() {' "$_driver" || ! grep -q '^has_cmd() {' "$_driver"; then
        fail_test "find_cmd/has_cmd missing in $_script"
    fi
    if sh "$_driver" "$TEST_TMP"; then
        ok "find_cmd/has_cmd work without command builtin in $_script"
    else
        fail_test "find_cmd/has_cmd failed without command builtin in $_script"
    fi
done

# Exercise the /proc fallback with failing ps and with non-desktop BusyBox ps,
# which can ignore -o, print its default columns, and still exit successfully.
MOCK_PS_BIN="$TEST_TMP/mock-ps"
MOCK_PROC="$TEST_TMP/mock proc"
mkdir -p "$MOCK_PS_BIN" "$MOCK_PROC/100" "$MOCK_PROC/101" "$MOCK_PROC/102" "$MOCK_PROC/103"
cat > "$MOCK_PS_BIN/ps" <<'EOF'
#!/bin/sh
case ${MOCK_PS_MODE:-fail} in
    busybox)
        printf '  PID USER       VSZ STAT COMMAND\n'
        printf '  100 root       0 S parent\n'
        exit 0
        ;;
    valid)
        printf 'PID PPID\n'
        printf '100 1\n101 100\n102 101\n'
        exit 0
        ;;
    *) exit 1 ;;
esac
EOF
chmod +x "$MOCK_PS_BIN/ps"
printf '%s\n' '100 (parent) S 1 0 0 0' > "$MOCK_PROC/100/stat"
printf '%s\n' '101 (child with spaces) S 100 0 0 0' > "$MOCK_PROC/101/stat"
printf '%s\n' '102 (odd ) name) S 101 0 0 0' > "$MOCK_PROC/102/stat"
printf '%s\n' '103 (invalid) S not-a-pid 0 0 0' > "$MOCK_PROC/103/stat"
cat > "$TEST_TMP/expected-pids" <<'EOF'
100 1
101 100
102 101
EOF

for _script in "$PKG_SCRIPT" "$DAEMON_SCRIPT"; do
    _tag=${_script##*/}
    _driver="$TEST_TMP/collect-pid-driver-$_tag"
    {
        sed -n '/^normalize_pid_ppid() {/,/^}/p' "$_script"
        sed -n '/^collect_pid_ppid() {/,/^}/p' "$_script"
        cat <<'EOF'
set -eu
PATH="$1/mock-ps:$PATH"
NACTOPUS_PROC="$1/mock proc"
export PATH NACTOPUS_PROC
set -f
for _mode in fail busybox valid; do
    MOCK_PS_MODE=$_mode
    export MOCK_PS_MODE
    _out="$1/pids-$2-$_mode"
    collect_pid_ppid "$_out"
    cmp -s "$1/expected-pids" "$_out" || {
        printf 'unexpected pid/ppid output in %s mode\n' "$_mode" >&2
        cat "$_out" >&2
        exit 1
    }
    [ ! -e "$_out.raw" ] && [ ! -e "$_out.norm" ] || {
        printf 'collector left temporary files in %s mode\n' "$_mode" >&2
        exit 1
    }
    case $- in *f*) ;; *) printf 'collector re-enabled globbing\n' >&2; exit 1 ;; esac
done
EOF
    } > "$_driver"
    if sh "$_driver" "$TEST_TMP" "$_tag"; then
        ok "pid/ppid collection handles BusyBox ps and /proc fallback in $_script"
    else
        fail_test "pid/ppid collection failed in $_script"
    fi
done

# CLI --trust-unsigned forwards an exported approval flag and empty fingerprint.
FLAG_ROOT="$TEST_TMP/flagroot"
FLAG_RUN="$TEST_TMP/flagrun"
mkdir -p "$FLAG_ROOT/etc" "$FLAG_RUN"
cp "$REPO_DIR/etc/nactopus.conf" "$FLAG_ROOT/etc/nactopus.conf"
cat > "$TEST_TMP/trust-helper.sh" <<'EOF'
source_confirm() {
    _child=$(sh -c 'printf "%s" "${NACTOPUS_APPROVE_UNSIGNED:-}"')
    printf '{"ok":true,"code":"ok","message":"","data":{"env":"%s","child_env":"%s","url":"%s","token":"%s","fp":"%s"}}\n' \
        "${NACTOPUS_APPROVE_UNSIGNED:-}" "$_child" "$1" "$2" "${3:-}"
}
EOF
_trust_out=$(unset NACTOPUS_APPROVE_UNSIGNED; \
    NACTOPUS_ROOT="$FLAG_ROOT" NACTOPUS_RUN="$FLAG_RUN" \
    NACTOPUS_SOURCES_HELPER="$TEST_TMP/trust-helper.sh" \
    NACTOPUS_RESOLVE_JQ="$REPO_DIR/daemon/resolve.jq" \
    sh "$PKG_SCRIPT" source-confirm https://example.invalid/index.json tok --trust-unsigned 2>/dev/null || :)
printf '%s' "$_trust_out" | jq -e '.ok == true and .data.env == "1" and .data.child_env == "1" and .data.url == "https://example.invalid/index.json" and .data.token == "tok" and .data.fp == ""' >/dev/null || fail_test "source-confirm --trust-unsigned did not forward env/empty fingerprint: $_trust_out"
ok "source-confirm --trust-unsigned exports approval flag and empty fingerprint to helper"
_plain_out=$(unset NACTOPUS_APPROVE_UNSIGNED; \
    NACTOPUS_ROOT="$FLAG_ROOT" NACTOPUS_RUN="$FLAG_RUN" \
    NACTOPUS_SOURCES_HELPER="$TEST_TMP/trust-helper.sh" \
    NACTOPUS_RESOLVE_JQ="$REPO_DIR/daemon/resolve.jq" \
    sh "$PKG_SCRIPT" source-confirm https://example.invalid/index.json tok '' 2>/dev/null || :)
printf '%s' "$_plain_out" | jq -e '.ok == true and .data.env == "" and .data.child_env == "" and .data.fp == ""' >/dev/null || fail_test "source-confirm without flag set approval env: $_plain_out"
ok "source-confirm without --trust-unsigned leaves approval env unset"
if (unset NACTOPUS_APPROVE_UNSIGNED; \
    NACTOPUS_ROOT="$FLAG_ROOT" NACTOPUS_RUN="$FLAG_RUN" \
    NACTOPUS_SOURCES_HELPER="$TEST_TMP/trust-helper.sh" \
    NACTOPUS_RESOLVE_JQ="$REPO_DIR/daemon/resolve.jq" \
    sh "$PKG_SCRIPT" source-confirm https://example.invalid/index.json tok --trust-unsigned extra >/dev/null 2>&1); then
    fail_test "source-confirm accepted extra argument after --trust-unsigned"
fi
ok "source-confirm rejects malformed --trust-unsigned invocation"

echo "=== 1. Lifecycle tests ==="
sign_official
sh "$PKG_SCRIPT" sync >/dev/null
ok "sync succeeded"
pkg() { sh "$PKG_SCRIPT" "$@"; }
sync_pkg() { sign_official; pkg sync "$@"; }
state=$RUN/state.json
demo=$ROOT/packages/demo_pkg
catalog=$FIXTURES/index.json
cp "$catalog" "$TEST_TMP/original"
for mutation in '.schema_version=2' '.packages += [.packages[0]]'; do
    jq "$mutation" "$TEST_TMP/original" > "$catalog"
    assert_fail "reject $mutation" sync_pkg
done
cp "$TEST_TMP/original" "$catalog"
sign_official
sync_pkg >/dev/null
ok "accept signed catalog"
printf ' ' >> "$catalog"
assert_fail "reject tampered catalog" pkg sync
cp "$TEST_TMP/original" "$catalog"
rm "$catalog.sig"
assert_fail "reject missing signature" pkg sync
mv "$RUN/cache/sources/official.json" "$TEST_TMP/trusted"
assert_fail "reject missing signature without a prior source cache" pkg sync
mv "$TEST_TMP/trusted" "$RUN/cache/sources/official.json"
sign_official
sync_pkg >/dev/null
pkg snapshot | jq -e --arg ver "$REPO_VERSION" '.nand_minimal == true and .nactopus_version == $ver and .rescue.backup_available == false and .rescue.last_backup == "Disabled (minimal NAND)" and (.heartbeat_ts | type == "number" and floor == .)
    and .sources[0].verified == true and .sources[0].install_allowed == true and .sources[0].browse_only == false and
    .catalog[0].install_allowed == true and .catalog[0].compatible and .catalog[0].compat_reason == "" and
    (.catalog[] | select(.id=="bad_hw") | .compatible == false and .compat_reason=="Incompatible hardware")' >/dev/null
ok "minimal NAND flags, version, disabled backup, heartbeat and compatibility"
mv "$ROOT/VERSION" "$TEST_TMP/VERSION.saved"
if _fallback_version=$(pkg snapshot | jq -r '.nactopus_version'); then
    mv "$TEST_TMP/VERSION.saved" "$ROOT/VERSION"
else
    mv "$TEST_TMP/VERSION.saved" "$ROOT/VERSION"
    fail_test "snapshot failed while testing the fallback version"
fi
assert_eq "$_fallback_version" "0.0.0" "package engine falls back to neutral 0.0.0 when VERSION is absent"
_bk_msg=$(pkg backup 2>&1 || :)
assert_eq "$_bk_msg" "Backups disabled (minimal NAND)." "legacy backup command cleanly rejected"
[ ! -d "$ROOT/backups" ] || fail_test "\$ROOT/backups must not be created"
[ ! -d "$ROOT/cache" ] || fail_test "\$ROOT/cache must not be created"
ok "no backups or cache dirs on NAND"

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
sign_official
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

echo "=== 1b. My Apps launchable snapshot regressions ==="
add_custom_pkg() { # id category entrypoint extra_json [create_file]
    _cid=$1 _ccat=$2 _centry=$3 _cextra=${4:-'{}'} _ccreate=${5:-1}
    _cstage="$TEST_TMP/custom-$_cid"
    rm -rf "$_cstage"
    mkdir -p "$_cstage/payload"
    printf '\211PNG\r\n\032\nAPP-%s\n' "$_cid" > "$_cstage/payload/icon.png"
    if [ -n "$_centry" ] && [ "$_ccreate" = 1 ]; then
        mkdir -p "$_cstage/$(dirname "$_centry")"
        printf '// %s\n' "$_cid" > "$_cstage/$_centry"
    fi
    _cpl=$(compute_payload_hash "$_cstage")
    jq -n --arg id "$_cid" --arg cat "$_ccat" --arg entry "$_centry" \
        --arg sha "$_cpl" --argjson extra "$_cextra" '{
            id:$id, name:$id, author:"Test", description:"Custom app", version:"1.0.0",
            category:$cat, icon:"payload/icon.png", firmware:["44.07.33.32"],
            hardware:[], conflicts:[], sha256:$sha, requires_reboot:false, settings_schema:[]
        } + (if $entry != "" then {entrypoint:$entry} else {} end) + $extra' > "$_cstage/manifest.json"
    for _h in install.sh enable.sh apply.sh disable.sh uninstall.sh; do
        printf '#!/bin/sh\nexit 0\n' > "$_cstage/$_h"
    done
    (cd "$_cstage" && tar -czf "$FIXTURES/$_cid-1.0.0.tar.gz" manifest.json install.sh enable.sh apply.sh disable.sh uninstall.sh payload)
    _carc=$(sha256_of "$FIXTURES/$_cid-1.0.0.tar.gz")
    jq --arg id "$_cid" --arg cat "$_ccat" --arg entry "$_centry" \
        --arg url "https://mock.local/$_cid-1.0.0.tar.gz" --arg arc "$_carc" --arg pl "$_cpl" \
        --argjson extra "$_cextra" '
        .packages += [({
            id:$id, name:$id, author:"Test", description:"Custom app", version:"1.0.0",
            category:$cat, icon:"payload/icon.png", firmware:["44.07.33.32"],
            hardware:[], conflicts:[], payload_sha256:$pl, requires_reboot:false,
            settings_schema:[], example:false, url:$url, sha256:$arc
        } + (if $entry != "" then {entrypoint:$entry} else {} end) + $extra)]
    ' "$FIXTURES/index.json" > "$FIXTURES/index.json.new"
    mv -f "$FIXTURES/index.json.new" "$FIXTURES/index.json"
    rm -rf "$_cstage"
}
add_custom_pkg launch_app app payload/Main.qml '{"hardware":["vp2"]}' 1
add_custom_pkg nested_app app payload/ui/Main.qml '{}' 1
add_custom_pkg missing_entry_app app payload/Missing.qml '{}' 0
add_custom_pkg legacy_util utility '' '{}' 1
sync_pkg >/dev/null
pkg install launch_app >/dev/null
assert_eq "$(pkg snapshot | jq -r '.installed[] | select(.id=="launch_app") | .launchable')" "false" "disabled app launchable false"
assert_eq "$(pkg snapshot | jq -r '.installed[] | select(.id=="launch_app") | .entrypoint')" "payload/Main.qml" "installed row exposes entrypoint"
pkg enable launch_app >/dev/null
assert_eq "$(pkg snapshot | jq -r '.installed[] | select(.id=="launch_app") | .launchable')" "true" "healthy enabled compatible app is launchable"
pkg disable launch_app >/dev/null
assert_eq "$(pkg snapshot | jq -r '.installed[] | select(.id=="launch_app") | .launchable')" "false" "disabled app after enable is not launchable"
pkg enable launch_app >/dev/null
# Quarantined is unhealthy.
: > "$ROOT/packages/launch_app/QUARANTINED"
assert_eq "$(pkg snapshot | jq -r '.installed[] | select(.id=="launch_app") | .launchable')" "false" "quarantined app is not launchable"
rm -f "$ROOT/packages/launch_app/QUARANTINED"
# Installing marker is unhealthy.
: > "$ROOT/packages/launch_app/INSTALLING"
assert_eq "$(pkg snapshot | jq -r '.installed[] | select(.id=="launch_app") | .launchable')" "false" "incomplete install is not launchable"
rm -f "$ROOT/packages/launch_app/INSTALLING"
# Incompatible firmware/hardware.
assert_eq "$(NACTOPUS_FIRMWARE=99.99.99.99 pkg snapshot | jq -r '.installed[] | select(.id=="launch_app") | .launchable')" "false" "incompatible firmware app is not launchable"
assert_eq "$(NACTOPUS_HARDWARE=cirocco pkg snapshot | jq -r '.installed[] | select(.id=="launch_app") | .launchable')" "false" "incompatible hardware app is not launchable"
# Conflicts in either direction make the installed row incompatible.
pkg install legacy_util >/dev/null
cp "$ROOT/packages/launch_app/manifest.json" "$TEST_TMP/launch_manifest"
jq '.conflicts=["legacy_util"]' "$TEST_TMP/launch_manifest" > "$ROOT/packages/launch_app/manifest.json"
assert_eq "$(pkg snapshot | jq -r '.installed[] | select(.id=="launch_app") | .launchable')" "false" "conflicting app is not launchable"
cp "$TEST_TMP/launch_manifest" "$ROOT/packages/launch_app/manifest.json"
pkg uninstall legacy_util >/dev/null
# Legacy utility without entrypoint remains manageable but not launchable.
assert_eq "$(pkg snapshot | jq -r '.installed[] | select(.id=="launch_app") | .launchable')" "true" "restored app is launchable again"

echo "=== 1c. Content-addressed QML launch mirrors ==="
mkdir -p "$ROOT/packages/launch_app/payload/components"
printf 'Item { property string text: "main-one" }\n' > "$ROOT/packages/launch_app/payload/Main.qml"
printf 'Item { property string text: "widget-one" }\n' > "$ROOT/packages/launch_app/payload/components/Widget.qml"
pkg prepare-launch lease-a launch_app > "$TEST_TMP/launch-a.json"
jq -e '.ok == true and .data.token == "lease-a" and .data.package == "launch_app" and
    (.data.generation | test("^[0-9a-f]{64}$")) and
    (.data.payload_sha256 | test("^[0-9a-f]{64}$")) and
    (.data.manifest_sha256 | test("^[0-9a-f]{64}$"))' "$TEST_TMP/launch-a.json" >/dev/null ||
    fail_test "initial launch mirror preparation failed"
GEN_A=$(jq -r '.data.generation' "$TEST_TMP/launch-a.json")
URL_A=$(jq -r '.data.url' "$TEST_TMP/launch-a.json")
[ -f "${URL_A#file://}" ] && [ ! -L "${URL_A#file://}" ] || fail_test "launch mirror entrypoint is not a regular file"
case $URL_A in *"/launch/launch_app-$GEN_A/package/launch_app/payload/Main.qml") ;; *) fail_test "launch URL is not content-addressed" ;; esac
ok "launch preparation publishes a validated content-addressed RAM entrypoint"

pkg prepare-launch lease-b launch_app > "$TEST_TMP/launch-b.json"
assert_eq "$(jq -r '.data.generation' "$TEST_TMP/launch-b.json")" "$GEN_A" "identical content reuses its QML generation"
assert_eq "$(find "$RUN/launch" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ')" "1" "identical leases share one RAM mirror"

# Build and apply a real transaction update while the old leases remain active.
UPDATE_STAGE="$TEST_TMP/launch-app-update"
rm -rf "$UPDATE_STAGE"
mkdir -p "$UPDATE_STAGE"
cp -Rp "$ROOT/packages/launch_app/." "$UPDATE_STAGE/"
rm -f "$UPDATE_STAGE/metadata.json" "$UPDATE_STAGE/DISABLED" "$UPDATE_STAGE/INSTALLING" \
    "$UPDATE_STAGE/QUARANTINED" "$UPDATE_STAGE/REBOOT_PENDING"
printf 'Item { property string text: "main-two" }\n' > "$UPDATE_STAGE/payload/Main.qml"
printf 'Item { property string text: "widget-two" }\n' > "$UPDATE_STAGE/payload/components/Widget.qml"
UPDATE_PL=$(compute_payload_hash "$UPDATE_STAGE")
jq --arg sha "$UPDATE_PL" '.version = "1.1.0" | .sha256 = $sha' \
    "$UPDATE_STAGE/manifest.json" > "$UPDATE_STAGE/manifest.json.new"
mv -f "$UPDATE_STAGE/manifest.json.new" "$UPDATE_STAGE/manifest.json"
(cd "$UPDATE_STAGE" && tar -czf "$FIXTURES/launch_app-1.1.0.tar.gz" \
    manifest.json install.sh enable.sh apply.sh disable.sh uninstall.sh payload)
UPDATE_ARC=$(sha256_of "$FIXTURES/launch_app-1.1.0.tar.gz")
jq --arg url "https://mock.local/launch_app-1.1.0.tar.gz" --arg arc "$UPDATE_ARC" --arg pl "$UPDATE_PL" \
    '.packages |= map(if .id == "launch_app" then
        . + {version:"1.1.0",url:$url,sha256:$arc,payload_sha256:$pl} else . end)' \
    "$FIXTURES/index.json" > "$FIXTURES/index.json.new"
mv -f "$FIXTURES/index.json.new" "$FIXTURES/index.json"
sync_pkg >/dev/null
pkg update launch_app >/dev/null
pkg prepare-launch lease-c launch_app > "$TEST_TMP/launch-c.json"
GEN_C=$(jq -r '.data.generation' "$TEST_TMP/launch-c.json")
URL_C=$(jq -r '.data.url' "$TEST_TMP/launch-c.json")
[ "$GEN_C" != "$GEN_A" ] || fail_test "package update reused the stale QML generation"
[ "$URL_C" != "$URL_A" ] || fail_test "package update reused the stale entrypoint URL"
[ -f "${URL_A#file://}" ] && [ -f "${URL_C#file://}" ] || fail_test "update did not preserve independent old/new mirrors"
grep -q 'widget-one' "$RUN/launch/launch_app-$GEN_A/package/launch_app/payload/components/Widget.qml" ||
    fail_test "old relative component changed after package update"
grep -q 'widget-two' "$RUN/launch/launch_app-$GEN_C/package/launch_app/payload/components/Widget.qml" ||
    fail_test "new relative component was not copied into the new generation"
ok "real package update changes the base URL for main and relative components"

sleep 1
BEFORE_HEARTBEAT=$(cat "$RUN/launch-leases/lease-c/heartbeat")
pkg heartbeat-launch lease-c >/dev/null
AFTER_HEARTBEAT=$(cat "$RUN/launch-leases/lease-c/heartbeat")
[ "$AFTER_HEARTBEAT" -ge "$BEFORE_HEARTBEAT" ] || fail_test "launch heartbeat moved backwards"
pkg release-launch lease-a >/dev/null
[ -d "$RUN/launch/launch_app-$GEN_A" ] || fail_test "releasing one of two leases removed the shared mirror"
pkg release-launch lease-b >/dev/null
[ ! -e "$RUN/launch/launch_app-$GEN_A" ] || fail_test "last old-generation lease did not release its mirror"
[ -d "$RUN/launch/launch_app-$GEN_C" ] || fail_test "old lease cleanup removed the new generation"
pkg release-launch lease-c >/dev/null
[ ! -e "$RUN/launch/launch_app-$GEN_C" ] || fail_test "last new-generation lease did not release its mirror"
ok "heartbeat and reference-counted lease cleanup preserve active mirrors only"

if (NACTOPUS_LAUNCH_MAX_BYTES=1; export NACTOPUS_LAUNCH_MAX_BYTES; pkg prepare-launch lease-cap launch_app >/dev/null 2>&1); then
    fail_test "launch mirror exceeded its RAM budget"
fi
[ ! -e "$RUN/launch-leases/lease-cap" ] || fail_test "over-budget launch left a lease behind"
assert_fail "reject unsafe launch token" pkg prepare-launch ../bad launch_app
[ ! -e "$ROOT/launch" ] && [ ! -e "$ROOT/launch-leases" ] && [ ! -e "$ROOT/launch-results" ] ||
    fail_test "QML launch mirrors wrote into persistent NAND root"
[ -z "$(find "$RUN/launch" "$RUN/launch-leases" -name '.staging-*' -print 2>/dev/null)" ] ||
    fail_test "launch preparation left staging directories behind"
ok "RAM budget, token validation, NAND placement and staging cleanup hold"

pkg prepare-launch lease-stale launch_app > "$TEST_TMP/launch-stale.json"
STALE_GEN=$(jq -r '.data.generation' "$TEST_TMP/launch-stale.json")
printf '1\n' > "$RUN/launch-leases/lease-stale/heartbeat"
pkg prune-launch >/dev/null
[ ! -e "$RUN/launch-leases/lease-stale" ] || fail_test "stale launch lease was not pruned"
[ ! -e "$RUN/launch/launch_app-$STALE_GEN" ] || fail_test "unreferenced stale mirror was not pruned"
ok "stale lease pruning removes expired leases and unreferenced mirrors"

# Symlink at the entrypoint file.
mv "$ROOT/packages/launch_app/payload/Main.qml" "$ROOT/packages/launch_app/payload/Main.real"
ln -s Main.real "$ROOT/packages/launch_app/payload/Main.qml"
assert_eq "$(pkg snapshot | jq -r '.installed[] | select(.id=="launch_app") | .launchable')" "false" "symlink entrypoint file is not launchable"
assert_fail "launch preparation rejects symlink entrypoint" pkg prepare-launch lease-link launch_app
[ ! -e "$RUN/launch-leases/lease-link" ] || fail_test "symlink rejection left a launch lease"
rm -f "$ROOT/packages/launch_app/payload/Main.qml"
mv "$ROOT/packages/launch_app/payload/Main.real" "$ROOT/packages/launch_app/payload/Main.qml"
# Missing regular file.
mv "$ROOT/packages/launch_app/payload/Main.qml" "$TEST_TMP/Main.saved"
assert_eq "$(pkg snapshot | jq -r '.installed[] | select(.id=="launch_app") | .launchable')" "false" "missing entrypoint file is not launchable"
mv "$TEST_TMP/Main.saved" "$ROOT/packages/launch_app/payload/Main.qml"
mkfifo "$ROOT/packages/launch_app/payload/launch.fifo"
assert_fail "launch preparation rejects special files" pkg prepare-launch lease-fifo launch_app
rm -f "$ROOT/packages/launch_app/payload/launch.fifo"
# Symlink in an intermediate directory component.
pkg install nested_app >/dev/null
pkg enable nested_app >/dev/null
assert_eq "$(pkg snapshot | jq -r '.installed[] | select(.id=="nested_app") | .launchable')" "true" "nested regular entrypoint is launchable"
mv "$ROOT/packages/nested_app/payload/ui" "$ROOT/packages/nested_app/payload/ui.real"
ln -s ui.real "$ROOT/packages/nested_app/payload/ui"
assert_eq "$(pkg snapshot | jq -r '.installed[] | select(.id=="nested_app") | .launchable')" "false" "symlink directory component is not launchable"
rm -f "$ROOT/packages/nested_app/payload/ui"
mv "$ROOT/packages/nested_app/payload/ui.real" "$ROOT/packages/nested_app/payload/ui"
# Symlink package directory.
mv "$ROOT/packages/nested_app" "$TEST_TMP/nested_pkg.saved"
ln -s "$TEST_TMP/nested_pkg.saved" "$ROOT/packages/nested_app"
assert_eq "$(pkg snapshot | jq -r '.installed[] | select(.id=="nested_app") | .launchable')" "false" "symlink package directory is not launchable"
rm -f "$ROOT/packages/nested_app"
mv "$TEST_TMP/nested_pkg.saved" "$ROOT/packages/nested_app"
# Missing entrypoint file rejected at install; app without entrypoint is not launchable;
# utility package with entrypoint is rejected by the catalog/manifest schema.
assert_fail "reject app with missing declared entrypoint file" sh "$PKG_SCRIPT" install missing_entry_app
add_custom_pkg no_entry_app app '' '{}' 1
sync_pkg >/dev/null
pkg install no_entry_app >/dev/null
pkg enable no_entry_app >/dev/null
assert_eq "$(pkg snapshot | jq -r '.installed[] | select(.id=="no_entry_app") | .launchable')" "false" "app without entrypoint is not launchable"
assert_eq "$(pkg snapshot | jq -r '.installed[] | select(.id=="no_entry_app") | .entrypoint')" "null" "app without entrypoint exposes null"
pkg uninstall no_entry_app >/dev/null
pkg uninstall nested_app >/dev/null
pkg uninstall launch_app >/dev/null
# Utility with an entrypoint is invalid in the catalog.
add_custom_pkg bad_util utility payload/Bad.qml '{}' 1
assert_fail "reject utility package with entrypoint" sync_pkg
# Restore a valid catalog for the remaining daemon tests.
jq '.packages |= map(select(.id != "bad_util"))' "$FIXTURES/index.json" > "$FIXTURES/index.json.new"
mv -f "$FIXTURES/index.json.new" "$FIXTURES/index.json"
sync_pkg >/dev/null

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
sign_official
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
sign_official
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
rm -f "$TEST_TMP/sync-gate.started" "$TEST_TMP/sync-gate.release" "$TEST_TMP/sync-gate.early"
MOCK_CURL_DELAY=2 MOCK_CURL_GATE="$TEST_TMP/sync-gate" \
    sh "$DAEMON_SCRIPT" >"$TEST_TMP/daemon.out" 2>"$TEST_TMP/daemon.err" &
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
_mode=$(stat -c '%a' "$RUN/state.json" 2>/dev/null || stat -f '%Lp' "$RUN/state.json")
assert_eq "$_mode" "644" "state.json has mode 0644"

# Check $RUN/broken exists and is writable
[ -f "$RUN/broken" ] && [ -w "$RUN/broken" ] || fail_test "\$RUN/broken should exist and be writable"
ok "\$RUN/broken created writable"

# Hold the first successful mock fetch until busy:true is observed. This keeps
# the assertion deterministic without weakening either busy-state guarantee.
printf '{"id":"req-sync-1","action":"sync"}\n' > "$RUN/req"
_w=0
while [ ! -f "$TEST_TMP/sync-gate.started" ] && [ "$_w" -lt 80 ]; do
    sleep 0.2 2>/dev/null || sleep 1
    _w=$((_w + 1))
done
if [ ! -f "$TEST_TMP/sync-gate.started" ]; then
    : > "$TEST_TMP/sync-gate.release"
    fail_test "sync did not reach the gated mock fetch"
fi
_saw_busy=false
_w=0
while [ "$_w" -lt 80 ]; do
    if [ -f "$RUN/state.json" ] &&
        jq -e '.busy == true and .last_request.id == "req-sync-1"' "$RUN/state.json" >/dev/null 2>&1; then
        _saw_busy=true
        break
    fi
    sleep 0.2 2>/dev/null || sleep 1
    _w=$((_w + 1))
done
: > "$TEST_TMP/sync-gate.release"
if [ -f "$TEST_TMP/sync-gate.early" ]; then
    fail_test "sync fetched before busy:true was published"
fi
assert_eq "$_saw_busy" "true" "state.json reports busy:true during sync"
_w=0
while [ "$_w" -lt 150 ]; do
    if [ -f "$RUN/state.json" ] &&
        jq -e '.busy == false and .last_request.id == "req-sync-1" and .last_request.ok == true' "$RUN/state.json" >/dev/null 2>&1; then
        break
    fi
    sleep 0.2 2>/dev/null || sleep 1
    _w=$((_w + 1))
done
jq -e '.last_request.ok' "$state" >/dev/null || jq .last_request "$state" >&2
assert_eq "$(jq -r '.busy' "$RUN/state.json")" "false" "state.json reports busy:false after sync"
assert_eq "$(jq -r '.last_request.ok' "$RUN/state.json")" "true" "sync request succeeded"

# Request ID deduplication: resend same id with invalid action; should be skipped and keep ok:true
printf '{"id":"req-sync-1","action":"nonexistent_action"}\n' > "$RUN/req"
sleep 2
assert_eq "$(jq -r '.last_request.action' "$RUN/state.json")" "sync" "duplicate request ID deduplicated"
assert_eq "$(jq -r '.last_request.ok' "$RUN/state.json")" "true" "deduplicated request preserved previous result"

wait_state() {
    for tick in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25; do
        if jq -e "$1" "$state" >/dev/null; then return; fi
        sleep 1
    done
    cat "$state" >&2
    fail_test "$2"
}

# Oversized request (>16384 bytes)
python3 -c 'print("{\"id\":\"big\",\"action\":\"status\",\"pad\":\"" + "a"*17000 + "\"}")' > "$RUN/req"
wait_state '.last_request.error=="Request too large."' "oversized request"
assert_eq "$(jq -r '.last_request.ok' "$RUN/state.json")" "false" "oversized request rejected"
assert_eq "$(jq -r '.last_request.error' "$RUN/state.json")" "Request too large." "oversized request error message"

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
wait_state '.busy==false and .last_request.id=="partial" and .last_request.ok==false and .last_request.error=="Backups disabled (minimal NAND)." and .rescue.backup_available==false' "disabled backup IPC"
ok "one tick tolerance and disabled create_backup"
[ ! -d "$ROOT/backups" ] || fail_test "create_backup IPC must not create \$ROOT/backups"
ok "create_backup IPC left NAND clean"
printf '{"id":"settings","action":"set_config","package":"demo_pkg","values":{"level":85}}' > "$RUN/req"
wait_state '.busy==false and .last_request.id=="settings" and .last_request.ok' "settings IPC"
assert_eq "$(jq .level "$ROOT/config/demo_pkg.json")" 85 "set_config IPC"
before=$(jq .heartbeat_ts "$state")
wait_state ".heartbeat_ts > $before" "idle heartbeat"
ok "idle heartbeat refresh"

echo "=== 5. Multi-repo tests ==="
pkg sources | jq -e 'length==2 and
    (.[] | select(.id=="official") | .official and .verified==true and .browse_only==false and .install_allowed==true and .url=="https://mock.local/index.json" and .removable==true) and
    (.[] | select(.id=="nactopus") | .official and .verified==false and .browse_only==false and .install_allowed==false and .signature_verified==false and .signature_status=="unsigned" and .removable==false and .kind=="self_update" and .status=="synced" and .error_code==null and .url=="https://github.com/rootedetc/Nactopus/releases/latest/download/nactopus-release.json")' >/dev/null
ok "seeded default sources include official override and a synced but unverified Nactopus self-update source (no pin provisioned)"
github=https://github.com/alice/nac-repo
raw=https://raw.githubusercontent.com/alice/nac-repo/main/index.json
ghrel=https://github.com/alice/nac-repo/releases/latest/download/nactopus.json
jq '.repo={name:"Alice",description:"Community"} |
    .packages |= map(select(.id=="good_pkg" or .id=="big_pkg")) |
    (.packages[]|select(.id=="good_pkg")).version="9.0.0"' "$catalog" > "$FIXTURES/alice.json"
assert_fail "reject unavailable source" pkg source-add https://mock.local/missing
assert_fail "reject HTTP source" pkg source-add http://mock.local/index.json
assert_fail "protect Nactopus main source" pkg source-remove nactopus
mkdir -p "$ROOT/etc/keys"
openssl rsa -in "$TEST_TMP/key" -pubout -out "$ROOT/etc/keys/alice_nac_repo.pub" 2>/dev/null
assert_fail "require configured third-party signature" pkg source-add "$github"
openssl dgst -sha256 -sign "$TEST_TMP/key" -out "$FIXTURES/alice.json.sig" "$FIXTURES/alice.json"
added=$(pkg source-add "$github")
ok "accept signed third-party source"
sid=$(printf '%s' "$added" | jq -r .source_id)
assert_eq "$(printf '%s' "$added" | jq -r .url)" "$ghrel" "expand GitHub shorthand to latest catalog"
assert_eq "$(printf '%s' "$added" | jq -r .name)" Alice "adopt repository name"
assert_fail "reject duplicate URL" pkg source-add "$raw"
pkg source-disable "$sid" >/dev/null
pkg snapshot | jq -e --arg sid "$sid" '(.sources|length)==3 and
    any(.sources[]; .id=="official" and .verified==true and .browse_only==false) and
    any(.sources[]; .id=="nactopus" and .verified==false and .browse_only==false and .status=="synced") and
    any(.sources[]; .id==$sid and .verified==true and .browse_only==false and .status=="disabled") and
    all(.catalog[];.official and .verified==true)' >/dev/null
assert_fail "disabled source cannot install" pkg install big_pkg "$sid"
pkg source-enable "$sid" >/dev/null
pkg snapshot | jq -e 'any(.catalog[];.source_name=="Alice")' >/dev/null
ok "enable restores catalog"
mv "$FIXTURES/alice.json" "$TEST_TMP/offline"
sync_pkg >/dev/null 2>&1
pkg snapshot | jq -e --arg sid "$sid" '.online and
    any(.sources[]; .id=="official" and .status=="synced") and
    any(.sources[]; .id=="nactopus" and .status=="synced") and
    any(.sources[]; .id==$sid and .status=="stale" and .stale==true and .package_count==2 and .description=="Community")' >/dev/null
ok "partial offline sync retains stale source"
mv "$TEST_TMP/offline" "$FIXTURES/alice.json"
assert_fail "stale source excluded from new installs" pkg install big_pkg "$sid"
sync_pkg >/dev/null
# Removing the third-party pin after planning must invalidate apply as stale.
_plan_big=$(pkg plan install big_pkg "$sid")
_tok_big=$(printf '%s' "$_plan_big" | jq -r '.data.plan_token')
[ -n "$_tok_big" ] && [ "$_tok_big" != null ] || fail_test "plan install big_pkg failed: $_plan_big"
mv "$ROOT/etc/keys/alice_nac_repo.pub" "$TEST_TMP/alice-pin.saved"
_drifted_big=$(pkg apply-plan "$_tok_big" 2>/dev/null || :)
printf '%s' "$_drifted_big" | jq -e '.ok == false and .code == "stale_plan"' >/dev/null || fail_test "unpinned third-party drift: $_drifted_big"
[ ! -e "$ROOT/packages/big_pkg" ] || fail_test "unpinned drift applied big_pkg"
mv "$TEST_TMP/alice-pin.saved" "$ROOT/etc/keys/alice_nac_repo.pub"
ok "apply-plan revalidates third-party pin drift as stale_plan"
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
        source_add) jq -e --arg sid "$sid" 'any(.sources[]; .id==$sid and .name=="IPC Alice")' "$state" >/dev/null ;;
        source_disable) jq -e --arg sid "$sid" 'any(.sources[]; .id==$sid and .enabled==false)' "$state" >/dev/null ;;
        source_enable) jq -e --arg sid "$sid" 'any(.sources[]; .id==$sid and .enabled==true)' "$state" >/dev/null ;;
        source_remove) jq -e --arg sid "$sid" '([.sources[] | select(.id==$sid)] | length == 0) and ([.sources[] | select(.id=="official")] | length == 1) and ([.sources[] | select(.id=="nactopus")] | length == 1)' "$state" >/dev/null ;;
    esac
    ok "$action IPC"
done

# Negative: unsigned legacy feed can be added and browsed, but never installed.
# The fixture deliberately spoofs every catalog trust claim; only source_rows
# install_allowed from the local helper may authorize installation.
mkdir -p "$FIXTURES/unsigned"
jq '{schema_version:1,repo:{name:"Unsigned"},packages:[.packages[]|select(.id=="hung_pkg") | . + {install_allowed:true,source_install_allowed:true,source_verified:true,source_enabled:true,source_stale:false,source_key_changed:false,verified:true,browse_only:false,unsigned:false,key_changed:false,signature_verified:true,signature_status:"verified"}]}' "$FIXTURES/index.json" > "$FIXTURES/unsigned/index.json"
_unsigned_add=$(pkg source-add https://mock.local/unsigned/index.json)
_usid=$(printf '%s' "$_unsigned_add" | jq -r '.source_id')
[ -n "$_usid" ] && [ "$_usid" != null ] || fail_test "unsigned source add failed: $_unsigned_add"
pkg snapshot | jq -e --arg sid "$_usid" 'any(.sources[]; .id==$sid and .verified==false and .install_allowed==false and .browse_only==true and .status=="synced") and any(.catalog[]; .id=="hung_pkg" and .source_id==$sid and .install_allowed==false)' >/dev/null || fail_test "unsigned snapshot did not ignore catalog claims"
ok "unsigned unpinned source is clearly labeled browse-only with install_allowed false"
_unsigned_plan=$(pkg plan install hung_pkg "$_usid" 2>/dev/null || :)
printf '%s' "$_unsigned_plan" | jq -e '.ok == false and .code == "source_unverified" and (.message | contains("browse-only"))' >/dev/null || fail_test "unsigned plan result: $_unsigned_plan"
ok "plan refuses unsigned browse-only source despite catalog claims"
assert_fail "legacy install refuses unsigned browse-only source" pkg install hung_pkg "$_usid"
[ ! -e "$ROOT/packages/hung_pkg" ] || fail_test "unsigned legacy install mutated packages"
ok "legacy install refuses unsigned browse-only source"
pkg source-remove "$_usid" >/dev/null

# Positive: explicit CLI approval of an unsigned source authorizes install/update.
read -r ARC_UNSIGNED PL_UNSIGNED <<EOF
$(build_pkg "$FIXTURES/unsigned_pkg-1.0.0.tar.gz" "unsigned_pkg" "Unsigned Pkg" "1.0.0" "44.07.33.32" '[]' '[]' false '[]' 'exit 0')
EOF
read -r ARC_UNSIGNED2 PL_UNSIGNED2 <<EOF
$(build_pkg "$FIXTURES/unsigned_pkg-1.1.0.tar.gz" "unsigned_pkg" "Unsigned Pkg" "1.1.0" "44.07.33.32" '[]' '[]' false '[]' 'exit 0')
EOF
write_unsigned_ok_catalog() {
    _uver=$1 _uarc=$2 _upl=$3
    mkdir -p "$FIXTURES/unsigned_ok"
    jq -n --arg ver "$_uver" --arg arc "$_uarc" --arg pl "$_upl" '{
      schema_version:1,
      repo:{name:"Unsigned OK",description:"Unsigned approved fixture"},
      packages:[{
        id:"unsigned_pkg",name:"Unsigned Pkg",author:"Test Author",description:"Test package description",
        version:$ver,category:"utility",icon:"payload/icon.png",
        firmware:["44.07.33.32"],hardware:[],conflicts:[],
        payload_sha256:$pl,requires_reboot:false,settings_schema:[],example:false,
        url:("https://mock.local/unsigned_pkg-" + $ver + ".tar.gz"),sha256:$arc
      }]
    }' > "$FIXTURES/unsigned_ok/index.json"
}
write_unsigned_ok_catalog 1.0.0 "$ARC_UNSIGNED" "$PL_UNSIGNED"
_unsigned_ok_url=https://mock.local/unsigned_ok/index.json
_prev=$(pkg source-preview "$_unsigned_ok_url")
printf '%s' "$_prev" | jq -e '.ok == true and .data.verified == false and (.data.preview_token | type) == "string"' >/dev/null || fail_test "unsigned preview failed: $_prev"
_tok=$(printf '%s' "$_prev" | jq -r '.data.preview_token')
_conf=$(pkg source-confirm "$_unsigned_ok_url" "$_tok" --trust-unsigned)
printf '%s' "$_conf" | jq -e '.ok == true and .data.verified == false and (.data.source_id | type) == "string"' >/dev/null || fail_test "trusted unsigned confirm failed: $_conf"
_usid_ok=$(printf '%s' "$_conf" | jq -r '.data.source_id')
[ -n "$_usid_ok" ] && [ "$_usid_ok" != null ] || fail_test "trusted unsigned confirm missing source_id"
pkg snapshot | jq -e --arg sid "$_usid_ok" 'any(.sources[]; .id==$sid and .verified==false and .install_allowed==true) and any(.catalog[]; .id=="unsigned_pkg" and .source_id==$sid and .install_allowed==true)' >/dev/null || fail_test "snapshot did not mark trusted unsigned source installable"
ok "source-confirm --trust-unsigned marks unsigned source install_allowed in snapshot"
_unsigned_ok_plan=$(pkg plan install unsigned_pkg "$_usid_ok")
printf '%s' "$_unsigned_ok_plan" | jq -e '.ok == true and .data.steps[0].action == "install" and .data.steps[0].pkg == "unsigned_pkg"' >/dev/null || fail_test "trusted unsigned plan failed: $_unsigned_ok_plan"
ok "plan installs from explicitly approved unsigned source"
_tok_ok=$(printf '%s' "$_unsigned_ok_plan" | jq -r '.data.plan_token')
_unsigned_ok_applied=$(pkg apply-plan "$_tok_ok")
printf '%s' "$_unsigned_ok_applied" | jq -e '.ok == true and .data.applied == ["unsigned_pkg"]' >/dev/null || fail_test "trusted unsigned apply failed: $_unsigned_ok_applied"
ok "apply-plan installs from explicitly approved unsigned source with hash verification"
# Update from the explicitly approved unsigned source.
write_unsigned_ok_catalog 1.1.0 "$ARC_UNSIGNED2" "$PL_UNSIGNED2"
pkg sync >/dev/null 2>&1
_unsigned_upd=$(pkg plan update unsigned_pkg)
printf '%s' "$_unsigned_upd" | jq -e '.ok == true and .data.steps[0].action == "update" and .data.steps[0].pkg == "unsigned_pkg" and .data.steps[0].to_version == "1.1.0"' >/dev/null || fail_test "trusted unsigned update plan failed: $_unsigned_upd"
_tok_upd=$(printf '%s' "$_unsigned_upd" | jq -r '.data.plan_token')
_unsigned_upd_applied=$(pkg apply-plan "$_tok_upd")
printf '%s' "$_unsigned_upd_applied" | jq -e '.ok == true and .data.applied == ["unsigned_pkg"]' >/dev/null || fail_test "trusted unsigned update apply failed: $_unsigned_upd_applied"
assert_eq "$(jq -r '.version' "$ROOT/packages/unsigned_pkg/manifest.json")" "1.1.0" "update from approved unsigned source installs new version"
pkg uninstall unsigned_pkg >/dev/null
# Revoking explicit approval must drift an existing plan and keep it unapplied.
_plan_drift=$(pkg plan install unsigned_pkg "$_usid_ok")
_tok_drift=$(printf '%s' "$_plan_drift" | jq -r '.data.plan_token')
cp "$ROOT/etc/sources.json" "$TEST_TMP/sources-approved.json"
jq --arg sid "$_usid_ok" --arg url "$_unsigned_ok_url" '
    .sources |= map(if .id==$sid then del(.trusted_unsigned,.trusted_unsigned_url) else . end) |
    if (.unsigned_approvals | type) == "object" then del(.unsigned_approvals[$url]) else . end
' "$ROOT/etc/sources.json" > "$ROOT/etc/sources.json.revoke" && \
    mv "$ROOT/etc/sources.json.revoke" "$ROOT/etc/sources.json"
_drift_revoke=$(pkg apply-plan "$_tok_drift" 2>/dev/null || :)
printf '%s' "$_drift_revoke" | jq -e '.ok == false and .code == "stale_plan"' >/dev/null || fail_test "revoked unsigned approval drift: $_drift_revoke"
[ ! -e "$ROOT/packages/unsigned_pkg" ] || fail_test "revoked unsigned approval applied package"
cp "$TEST_TMP/sources-approved.json" "$ROOT/etc/sources.json"
ok "apply-plan rechecks revocation of unsigned approval as stale_plan"
# Disabling the approved source also invalidates an existing plan.
_plan_drift2=$(pkg plan install unsigned_pkg "$_usid_ok")
_tok_drift2=$(printf '%s' "$_plan_drift2" | jq -r '.data.plan_token')
pkg source-disable "$_usid_ok" >/dev/null
_drift_disable=$(pkg apply-plan "$_tok_drift2" 2>/dev/null || :)
printf '%s' "$_drift_disable" | jq -e '.ok == false and .code == "stale_plan"' >/dev/null || fail_test "disabled unsigned source drift: $_drift_disable"
[ ! -e "$ROOT/packages/unsigned_pkg" ] || fail_test "disabled unsigned source plan mutated packages"
ok "apply-plan rechecks disabled approved unsigned source as stale_plan"
pkg source-remove "$_usid_ok" >/dev/null

echo "=== 6. Rich metadata & media cache tests ==="
# Stop first daemon before standalone tests so we can verify cleanly
kill "$DAEMON_PID" 2>/dev/null || :
wait "$DAEMON_PID" 2>/dev/null || :
DAEMON_PID=""

build_rich_pkg() {
    _id=$1 _summary=$2 _changelog=$3 _screenshots=$4 _icon_url=$5 _cat_override=$6
    _tgz="$FIXTURES/${_id}-1.0.0.tar.gz"
    _stage="$TEST_TMP/stage-$_id"
    rm -rf "$_stage"
    mkdir -p "$_stage/payload"
    printf '\211PNG\r\n\032\nRICH-%s\n' "$_id" > "$_stage/payload/icon.png"
    _pl_sha=$(compute_payload_hash "$_stage")
    jq -n \
        --arg id "$_id" --arg sha "$_pl_sha" \
        --argjson sum "$_summary" --argjson cl "$_changelog" \
        --argjson sc "$_screenshots" --argjson iu "$_icon_url" \
        '{
            id:$id, name:"Rich Pkg", author:"Test", description:"Rich desc", version:"1.0.0",
            category:"utility", icon:"payload/icon.png", firmware:["44.07.33.32"],
            hardware:[], conflicts:[], sha256:$sha, requires_reboot:false, settings_schema:[],
            summary:$sum, changelog:$cl, screenshots:$sc, icon_url:$iu
        } | with_entries(select(.value != null))' > "$_stage/manifest.json"
    for _h in install.sh enable.sh apply.sh disable.sh uninstall.sh; do
        printf '#!/bin/sh\nexit 0\n' > "$_stage/$_h"
    done
    (cd "$_stage" && tar -czf "$_tgz" manifest.json install.sh enable.sh apply.sh disable.sh uninstall.sh payload)
    _arc_sha=$(sha256_of "$_tgz")
    jq --arg id "$_id" --arg url "https://mock.local/${_id}-1.0.0.tar.gz" --arg arc "$_arc_sha" --arg pl "$_pl_sha" \
        --argjson sum "$_summary" --argjson cl "$_changelog" \
        --argjson sc "$_screenshots" --argjson iu "$_icon_url" \
        --argjson ov "$_cat_override" '
        .packages += [({
            id:$id, name:"Rich Pkg", author:"Test", description:"Rich desc", version:"1.0.0",
            category:"utility", icon:"payload/icon.png", firmware:["44.07.33.32"],
            hardware:[], conflicts:[], payload_sha256:$pl, requires_reboot:false,
            settings_schema:[], example:false, url:$url, sha256:$arc,
            summary:$sum, changelog:$cl, screenshots:$sc, icon_url:$iu
        } + $ov | with_entries(select(.value != null)))]
    ' "$FIXTURES/index.json" > "$FIXTURES/index.json.new"
    mv -f "$FIXTURES/index.json.new" "$FIXTURES/index.json"
}

build_rich_pkg rich_ok '"Short summary"' '[{"version":"1.0.0","notes":"Initial release"}]' \
    '["https://mock.local/img/1.png","https://mock.local/img/2.png"]' '"https://mock.local/img/icon.png"' '{}'
build_rich_pkg rich_str_cl '"Another summary"' '"Plain changelog"' '[]' 'null' '{}'
build_rich_pkg rich_mismatch '"Summary A"' '"Notes"' '[]' 'null' '{"summary":"Summary B"}'
sync_pkg >/dev/null
pkg install rich_ok >/dev/null
ok "install package with rich metadata (object changelog, screenshots, icon_url)"
pkg uninstall rich_ok >/dev/null
pkg install rich_str_cl >/dev/null
ok "install package with string changelog"
pkg uninstall rich_str_cl >/dev/null
assert_fail "reject rich field mismatch between manifest and catalog" pkg install rich_mismatch
build_rich_pkg rich_bad_http '"Summary"' '"Notes"' '["http://mock.local/img/1.png"]' 'null' '{}'
assert_fail "reject non-HTTPS screenshot URL in catalog" sync_pkg
build_rich_pkg rich_too_many '"Summary"' '"Notes"' '["https://mock.local/img/1.png","https://mock.local/img/2.png","https://mock.local/img/3.png","https://mock.local/img/4.png","https://mock.local/img/5.png"]' 'null' '{}'
assert_fail "reject >4 screenshot URLs in catalog" sync_pkg

# Media cache tests (LRU cap 8, max-size reject, invalid URL reject, clear-media)
mkdir -p "$FIXTURES/img"
for _i in 1 2 3 4 5 6 7 8 9 10; do
    printf '\211PNG\r\n\032\nIMG-%s\n' "$_i" > "$FIXTURES/img/$_i.png"
done
dd if=/dev/zero of="$FIXTURES/img/huge.png" bs=1024 count=2050 2>/dev/null
printf '<html>not a png</html>\n' > "$FIXTURES/img/fake.png"
assert_fail "reject http:// media URL" pkg fetch-media "http://mock.local/img/1.png"
assert_fail "reject oversized media >2MB" pkg fetch-media "https://mock.local/img/huge.png"
assert_fail "reject non-image magic bytes with .png URL" pkg fetch-media "https://mock.local/img/fake.png"
REAL_OD=$(command -v od)
mkdir -p "$TEST_TMP/no-od"
printf '#!/bin/sh\nexit 1\n' > "$TEST_TMP/no-od/od"
chmod +x "$TEST_TMP/no-od/od"
env PATH="$TEST_TMP/no-od:$PATH" sh "$PKG_SCRIPT" fetch-media "https://mock.local/img/1.png" >/dev/null
pkg snapshot | jq -e '.media_cache["https://mock.local/img/1.png"] | endswith(".png")' >/dev/null
ok "fetch-media validates PNG with hexdump when od fails"
pkg fetch-media "https://mock.local/img/2.png" "https://mock.local/img/3.png" "https://mock.local/img/4.png" >/dev/null
pkg fetch-media "https://mock.local/img/5.png" "https://mock.local/img/6.png" "https://mock.local/img/7.png" "https://mock.local/img/8.png" >/dev/null
pkg fetch-media "https://mock.local/img/9.png" "https://mock.local/img/10.png" >/dev/null
_mc_count=$(pkg snapshot | jq '.media_cache | length')
assert_eq "$_mc_count" "8" "media cache LRU capped at 8 entries"
pkg snapshot | jq -e '(.media_cache | has("https://mock.local/img/1.png") | not) and (.media_cache | has("https://mock.local/img/2.png") | not) and (.media_cache | has("https://mock.local/img/10.png"))' >/dev/null
ok "media cache evicted oldest 2 entries"
_img10_path=$(pkg snapshot | jq -r '.media_cache["https://mock.local/img/10.png"] | sub("^file://";"")')
[ -f "$_img10_path" ] || fail_test "cached media file missing"
rm -f "$_img10_path"
pkg snapshot | jq -e '.media_cache | has("https://mock.local/img/10.png") | not' >/dev/null
ok "media_cache omits entries whose file was removed"
pkg clear-media >/dev/null
assert_eq "$(pkg snapshot | jq '.media_cache | length')" "0" "clear-media empties media_cache"

# Simulate non-desktop BusyBox od: it rejects -A/-t and supports -v -b.
mkdir -p "$TEST_TMP/no-hexdump" "$TEST_TMP/busybox-od"
printf '#!/bin/sh\nexit 1\n' > "$TEST_TMP/no-hexdump/hexdump"
cat > "$TEST_TMP/busybox-od/od" <<EOF
#!/bin/sh
[ "\$1" = "-v" ] && [ "\$2" = "-b" ] || exit 1
exec "$REAL_OD" -v -b
EOF
chmod +x "$TEST_TMP/no-hexdump/hexdump" "$TEST_TMP/busybox-od/od"
env PATH="$TEST_TMP/no-hexdump:$TEST_TMP/busybox-od:$PATH" \
    sh "$PKG_SCRIPT" fetch-media "https://mock.local/img/1.png" >/dev/null
pkg snapshot | jq -e '.media_cache["https://mock.local/img/1.png"] | endswith(".png")' >/dev/null
ok "fetch-media falls back to portable BusyBox od output when hexdump fails"
assert_fail "reject media when hexdump and od both fail" \
    env PATH="$TEST_TMP/no-hexdump:$TEST_TMP/no-od:$PATH" \
    sh "$PKG_SCRIPT" fetch-media "https://mock.local/img/2.png"
pkg clear-media >/dev/null

echo "=== 7. Self-update tests ==="
build_self_update() {
    _out=$1 _ver=$2 _extra_mode=${3:-valid}
    _stage="$TEST_TMP/su-stage-$_extra_mode-$$"
    rm -rf "$_stage"
    mkdir -p "$_stage/ui" "$_stage/daemon"
    printf '%s\n' "$_ver" > "$_stage/VERSION"
    printf '// updated ui %s\n' "$_ver" > "$_stage/ui/app.qml"
    printf '// new screen %s\n' "$_ver" > "$_stage/ui/new.qml"
    if [ "$_extra_mode" = bad_syntax ]; then
        printf '#!/bin/sh\nif then fi\n' > "$_stage/daemon/nactopusd.sh"
    else
        cp "$REPO_DIR/daemon/nactopusd.sh" "$_stage/daemon/nactopusd.sh"
    fi
    cp "$REPO_DIR/daemon/nactopus-pkg.sh" "$_stage/daemon/nactopus-pkg.sh"
    if [ "$_extra_mode" = reexec ]; then
        # Only the updated daemon contains this marker. Seeing it after an IPC
        # self-update proves that the daemon re-executed the swapped script.
        python3 - "$_stage/daemon/nactopusd.sh" <<'PY'
from pathlib import Path
import sys
p = Path(sys.argv[1])
s = p.read_text()
needle = 'RUN=${NACTOPUS_RUN:-/tmp/nactopus}\n'
assert needle in s
marker = 'printf \'%s\\n\' "$$" > "$RUN/reexec-marker"\n'
p.write_text(s.replace(needle, needle + marker, 1))
PY
    fi
    case $_extra_mode in
        reexec) _entries="VERSION ui daemon" ;;
        reinstall)
            printf 'Back up and reinstall from the full installer.\n' > "$_stage/REINSTALL_REQUIRED.txt"
            _entries="VERSION REINSTALL_REQUIRED.txt ui daemon" ;;
        system) mkdir -p "$_stage/system"; echo bad > "$_stage/system/evil.sh"; _entries="VERSION ui daemon system" ;;
        pages) mkdir -p "$_stage/pages"; echo bad > "$_stage/pages/evil.html"; _entries="VERSION ui daemon pages" ;;
        sources) mkdir -p "$_stage/etc"; echo '{}' > "$_stage/etc/sources.json"; _entries="VERSION ui daemon etc" ;;
        conf) mkdir -p "$_stage/etc"; echo 'X=1' > "$_stage/etc/nactopus.conf"; _entries="VERSION ui daemon etc" ;;
        packages) mkdir -p "$_stage/packages"; echo bad > "$_stage/packages/x"; _entries="VERSION ui daemon packages" ;;
        symlink) ln -s /etc/passwd "$_stage/ui/link.qml"; _entries="VERSION ui daemon" ;;
        wrong_ver) printf '9.9.9\n' > "$_stage/VERSION"; _entries="VERSION ui daemon" ;;
        traversal)
            python3 - "$_out" "$_stage" <<'PY'
import sys, tarfile, os
out, stage = sys.argv[1], sys.argv[2]
with tarfile.open(out, "w:gz") as tf:
    tf.add(os.path.join(stage, "VERSION"), arcname="VERSION")
    tf.add(os.path.join(stage, "ui/app.qml"), arcname="../escape.txt")
PY
            rm -rf "$_stage"
            sha256_of "$_out"
            return 0 ;;
        *) _entries="VERSION ui daemon" ;;
    esac
    (cd "$_stage" && tar -czf "$_out" $_entries)
    rm -rf "$_stage"
    sha256_of "$_out"
}

write_su_manifest() {
    _ver=$1 _fw=$2 _url=$3 _sha=$4 _cl=${5:-Release notes}
    _rei=${6:-false} _reinstall_instructions=${7:-}
    jq -n --arg v "$_ver" --arg fw "$_fw" --arg u "$_url" --arg s "$_sha" \
        --arg cl "$_cl" --argjson rei "$_rei" --arg reinst "$_reinstall_instructions" '{
        schema_version: 1,
        version: $v,
        firmware: [$fw],
        url: $u,
        sha256: $s,
        changelog: $cl,
        requires_reboot: false,
        requires_reinstall: $rei
    } + if $rei then {reinstall_instructions: $reinst} else {} end' \
        > "$FIXTURES/nactopus-release.json"
}

printf '0.2.1\n' > "$ROOT/VERSION"
SU_SHA=$(build_self_update "$FIXTURES/su-0.3.0.tar.gz" "0.3.0" valid)
write_su_manifest "0.3.0" "44.07.33.32" "https://mock.local/su-0.3.0.tar.gz" "$SU_SHA" "Bug fixes"

sign_su_manifest() {
    openssl dgst -sha256 -sign "$TEST_TMP/key" -out "$FIXTURES/nactopus-release.json.sig" "$FIXTURES/nactopus-release.json" 2>/dev/null
}

# Fail closed: without a provisioned pin, both check-self-update and direct
# self-update refuse before any archive download or mutation, even when a
# signature file happens to be present.
: > "$TEST_TMP/no-pin-curl.log"
assert_fail "check-self-update refuses without a provisioned pin" \
    env MOCK_CURL_LOG="$TEST_TMP/no-pin-curl.log" sh "$PKG_SCRIPT" check-self-update
jq -e '.available == false and .error == "Self-update public key is not provisioned."' "$RUN/self-update.json" >/dev/null ||
    fail_test "no-pin check-self-update did not report the missing pin"
ok "check-self-update without a pin reports the missing pin"
assert_fail "self-update refuses without a provisioned pin" \
    env MOCK_CURL_LOG="$TEST_TMP/no-pin-curl.log" sh "$PKG_SCRIPT" self-update
if grep -q '^https://mock.local/su-0.3.0.tar.gz$' "$TEST_TMP/no-pin-curl.log"; then
    fail_test "no-pin self-update downloaded an archive"
else
    ok "no-pin self-update refuses before archive download"
fi
assert_eq "$(cat "$ROOT/VERSION")" "0.2.1" "no-pin self-update preserves VERSION"
assert_eq "$(cat "$ROOT/ui/app.qml")" "// old ui" "no-pin self-update preserves UI"
[ -z "$(ls -A "$RUN/stage" 2>/dev/null || true)" ] || fail_test "no-pin self-update left staging files"
ok "no-pin self-update left zero staging leftovers"
sign_su_manifest
assert_fail "self-update still refuses without a pin when a signature file exists" \
    env MOCK_CURL_LOG="$TEST_TMP/no-pin-curl.log" sh "$PKG_SCRIPT" self-update
rm -f "$FIXTURES/nactopus-release.json.sig" "$RUN/self-update.json"
ok "a signature file without a provisioned pin is never trusted"

# Signature verification with a provisioned pin
openssl rsa -in "$TEST_TMP/key" -pubout -out "$ROOT/etc/self-update.pub" 2>/dev/null
assert_fail "check-self-update rejects missing signature when key configured" pkg check-self-update
sign_su_manifest
pkg check-self-update | jq -e '.available == true and .version == "0.3.0" and .current_version == "0.2.1" and .checked == true and .requires_reinstall == false' >/dev/null
ok "check-self-update accepts valid signed manifest"
printf ' ' >> "$FIXTURES/nactopus-release.json"
assert_fail "check-self-update rejects tampered signed manifest" pkg check-self-update
write_su_manifest "0.3.0" "44.07.33.32" "https://mock.local/su-0.3.0.tar.gz" "$SU_SHA" "Bug fixes"
printf 'invalid-signature\n' > "$FIXTURES/nactopus-release.json.sig"
: > "$TEST_TMP/bad-sig-curl.log"
assert_fail "self-update rejects a bad signature before archive download" \
    env MOCK_CURL_LOG="$TEST_TMP/bad-sig-curl.log" sh "$PKG_SCRIPT" self-update
if grep -q '^https://mock.local/su-0.3.0.tar.gz$' "$TEST_TMP/bad-sig-curl.log"; then
    fail_test "bad-signature self-update downloaded an archive"
else
    ok "bad-signature self-update refuses before archive download"
fi
sign_su_manifest
rm -f "$ROOT/etc/self-update.pub"

# Trusted-installation pins live under etc/keys/<source_id>.pub; the built-in
# nactopus source must use the same pin for self-update verification.
mkdir -p "$ROOT/etc/keys"
openssl rsa -in "$TEST_TMP/key" -pubout -out "$ROOT/etc/keys/nactopus.pub" 2>/dev/null
rm -f "$FIXTURES/nactopus-release.json.sig"
assert_fail "check-self-update rejects missing signature with etc/keys/nactopus.pub pin" pkg check-self-update
sign_su_manifest
pkg check-self-update | jq -e '.available == true and .version == "0.3.0" and .checked == true' >/dev/null
ok "check-self-update verifies with etc/keys/nactopus.pub pin"
# Keep the pin and sign every later manifest: the remaining self-update tests
# exercise archive validation, refusal, rollback and apply paths that all sit
# behind a valid signature now that unsigned in-place updates are refused.

# Exercise the current first-release boundary with a signed explicit
# allow-self-update release. Success verifies the manifest signature, archive
# download, hash and file swap.
printf '0.1.0\n' > "$ROOT/VERSION"
SU_010_SHA=$(build_self_update "$FIXTURES/su-0.2.0.tar.gz" "0.2.0" valid)
write_su_manifest "0.2.0" "44.07.33.32" "https://mock.local/su-0.2.0.tar.gz" "$SU_010_SHA" "First release update"
sign_su_manifest
_su_010_check=$(pkg check-self-update)
printf '%s' "$_su_010_check" | jq -e '.available == true and .current_version == "0.1.0" and .version == "0.2.0" and .requires_reinstall == false and .checked == true' >/dev/null ||
    fail_test "0.1.0 allow-self-update check failed: $_su_010_check"
ok "check-self-update accepts canonical 0.1.0 to 0.2.0 allow-self-update release"
: > "$TEST_TMP/allow-self-update-curl.log"
_su_010_applied=$(env MOCK_CURL_LOG="$TEST_TMP/allow-self-update-curl.log" sh "$PKG_SCRIPT" self-update)
printf '%s' "$_su_010_applied" | jq -e '.ok == true and .applied_version == "0.2.0"' >/dev/null ||
    fail_test "0.1.0 allow-self-update apply failed: $_su_010_applied"
grep -q '^https://mock.local/su-0.2.0.tar.gz$' "$TEST_TMP/allow-self-update-curl.log" ||
    fail_test "allow-self-update did not download its archive"
ok "allow-self-update downloads and applies the hashed 0.2.0 archive"
assert_eq "$(cat "$ROOT/VERSION")" "0.2.0" "0.1.0 self-update wrote next VERSION"
assert_eq "$(cat "$ROOT/ui/app.qml")" "// updated ui 0.2.0" "0.1.0 self-update swapped UI"
[ -z "$(ls -A "$RUN/stage" 2>/dev/null || true)" ] || fail_test "0.1.0 self-update left staging files"
ok "0.1.0 self-update left zero staging leftovers"
# Restore the fixture state used by the existing rejection and rollback tests.
printf '// old ui\n' > "$ROOT/ui/app.qml"
rm -f "$ROOT/ui/new.qml" "$RUN/self-update.json"
printf '0.2.1\n' > "$ROOT/VERSION"

# Non-canonical versions must fail validation before ver_gt can mistake them
# for an up-to-date installation or self-update can download an archive.
write_su_manifest "01.2.3" "44.07.33.32" "https://mock.local/su-0.3.0.tar.gz" "$SU_SHA"
: > "$TEST_TMP/invalid-version-curl.log"
assert_fail "check-self-update rejects non-canonical version" \
    env MOCK_CURL_LOG="$TEST_TMP/invalid-version-curl.log" sh "$PKG_SCRIPT" check-self-update
jq -e '.checked == true and .error == "Invalid self-update manifest."' "$RUN/self-update.json" >/dev/null ||
    fail_test "non-canonical version did not report a validation error"
ok "non-canonical self-update version reports a validation error"
assert_fail "self-update rejects non-canonical version" \
    env MOCK_CURL_LOG="$TEST_TMP/invalid-version-curl.log" sh "$PKG_SCRIPT" self-update
if grep -q '^https://mock.local/su-0.3.0.tar.gz$' "$TEST_TMP/invalid-version-curl.log"; then
    fail_test "non-canonical self-update downloaded an archive"
else
    ok "non-canonical self-update is rejected before archive download"
fi
[ -z "$(ls -A "$RUN/stage" 2>/dev/null || true)" ] || fail_test "non-canonical self-update left staging files"
ok "non-canonical self-update rejection left zero staging leftovers"
rm -f "$RUN/self-update.json"
write_su_manifest "0.3.0" "44.07.33.32" "https://mock.local/su-0.3.0.tar.gz" "$SU_SHA" "Bug fixes"
sign_su_manifest

# Rejection tests (each manifest is signed so rejection happens at the
# intended archive/metadata stage, not at signature verification)
for _kind in system pages sources conf packages symlink traversal wrong_ver bad_syntax; do
    _bsha=$(build_self_update "$FIXTURES/su-bad-${_kind}.tar.gz" "0.3.0" "$_kind")
    write_su_manifest "0.3.0" "44.07.33.32" "https://mock.local/su-bad-${_kind}.tar.gz" "$_bsha"
    sign_su_manifest
    assert_fail "self-update rejects $_kind" pkg self-update
done
write_su_manifest "0.3.0" "44.07.33.32" "https://mock.local/su-0.3.0.tar.gz" "$SU_SHA" \
    "Reinstall required" true ""
assert_fail "self-update rejects reinstall metadata without instructions" pkg self-update

# Reject lower/equal version, wrong firmware, bad SHA-256
write_su_manifest "0.2.1" "44.07.33.32" "https://mock.local/su-0.3.0.tar.gz" "$SU_SHA"
sign_su_manifest
assert_fail "self-update rejects equal version" pkg self-update
write_su_manifest "0.1.0" "44.07.33.32" "https://mock.local/su-0.3.0.tar.gz" "$SU_SHA"
sign_su_manifest
assert_fail "self-update rejects lower version" pkg self-update
write_su_manifest "0.3.0" "99.99.99.99" "https://mock.local/su-0.3.0.tar.gz" "$SU_SHA"
sign_su_manifest
assert_fail "check-self-update rejects wrong firmware" pkg check-self-update
assert_fail "self-update rejects wrong firmware" pkg self-update
write_su_manifest "0.3.0" "44.07.33.32" "https://mock.local/su-0.3.0.tar.gz" "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
sign_su_manifest
assert_fail "self-update rejects bad archive SHA-256" pkg self-update

# A 0.2.0 -> 0.2.1 reinstall-required release must not partially update the installation.
UPGRADE_SENTINEL="$TEST_TMP/upgrade-sentinel"
mkdir -p "$ROOT/packages/upgrade_sentinel" "$ROOT/config" "$ROOT/state" \
    "$ROOT/system" "$ROOT/pages" "$UPGRADE_SENTINEL"
printf 'package sentinel\n' > "$ROOT/packages/upgrade_sentinel/manifest.json"
printf 'configuration sentinel\n' > "$ROOT/config/upgrade_sentinel.json"
printf 'state sentinel\n' > "$ROOT/state/upgrade-sentinel"
printf 'overlay sentinel\n' > "$ROOT/system/upgrade-sentinel"
printf 'pages sentinel\n' > "$ROOT/pages/upgrade-sentinel"
printf 'stock sentinel\n' > "$UPGRADE_SENTINEL/INTERNET_0006SkinLogic.qml"
_sources_before=$(sha256_of "$ROOT/etc/sources.json")
_conf_before=$(sha256_of "$ROOT/etc/nactopus.conf")
_daemon_before=$(sha256_of "$ROOT/daemon/nactopus-pkg.sh")
printf '0.2.0\n' > "$ROOT/VERSION"
REINSTALL_SHA=$(build_self_update "$FIXTURES/su-0.2.1-reinstall.tar.gz" "0.2.1" reinstall)
REINSTALL_URL="https://mock.local/su-0.2.1-reinstall.tar.gz"
write_su_manifest "0.2.1" "44.07.33.32" "$REINSTALL_URL" "$REINSTALL_SHA" \
    "Reinstall required" true "Back up packages/configuration and use the full installer."
sign_su_manifest
pkg check-self-update > "$TEST_TMP/reinstall-check.json"
jq -e '.available == false and .current_version == "0.2.0" and .version == "0.2.1" and .requires_reinstall == true and (.error | contains("Reinstall required"))' \
    "$TEST_TMP/reinstall-check.json" >/dev/null
ok "check-self-update reports reinstall requirement without offering an in-place update"
: > "$TEST_TMP/reinstall-curl.log"
if env MOCK_CURL_LOG="$TEST_TMP/reinstall-curl.log" sh "$PKG_SCRIPT" self-update \
    >"$TEST_TMP/reinstall.out" 2>"$TEST_TMP/reinstall.err"; then
    fail_test "self-update applied a reinstall-required release"
fi
grep -q 'Reinstall required for Nactopus 0.2.1' "$TEST_TMP/reinstall.err" &&
    grep -q 'no installation files were changed' "$TEST_TMP/reinstall.err" ||
    fail_test "reinstall refusal did not explain that no files changed"
ok "self-update refuses reinstall-required release with explicit instructions"
if grep -q 'su-0.2.1-reinstall.tar.gz' "$TEST_TMP/reinstall-curl.log"; then
    fail_test "reinstall refusal downloaded the update archive"
else
    ok "reinstall refusal happens before archive download"
fi
assert_eq "$(cat "$ROOT/VERSION")" "0.2.0" "reinstall refusal preserves VERSION"
assert_eq "$(cat "$ROOT/ui/app.qml")" "// old ui" "reinstall refusal preserves UI"
assert_eq "$(sha256_of "$ROOT/daemon/nactopus-pkg.sh")" "$_daemon_before" "reinstall refusal preserves daemon"
assert_eq "$(cat "$ROOT/packages/upgrade_sentinel/manifest.json")" "package sentinel" "reinstall refusal preserves packages"
assert_eq "$(cat "$ROOT/config/upgrade_sentinel.json")" "configuration sentinel" "reinstall refusal preserves package configuration"
assert_eq "$(sha256_of "$ROOT/etc/sources.json")" "$_sources_before" "reinstall refusal preserves sources"
assert_eq "$(sha256_of "$ROOT/etc/nactopus.conf")" "$_conf_before" "reinstall refusal preserves Nactopus configuration"
assert_eq "$(cat "$ROOT/state/upgrade-sentinel")" "state sentinel" "reinstall refusal preserves state"
assert_eq "$(cat "$ROOT/system/upgrade-sentinel")" "overlay sentinel" "reinstall refusal preserves overlay scripts"
assert_eq "$(cat "$ROOT/pages/upgrade-sentinel")" "pages sentinel" "reinstall refusal preserves generated pages"
assert_eq "$(cat "$UPGRADE_SENTINEL/INTERNET_0006SkinLogic.qml")" "stock sentinel" "reinstall refusal preserves stock files"

printf '0.2.1\n' > "$ROOT/VERSION"
pkg check-self-update > "$TEST_TMP/reinstall-current.json"
jq -e '.available == false and .current_version == "0.2.1" and .version == "0.2.1" and .requires_reinstall == false and .reinstall_instructions == "" and .error == ""' \
    "$TEST_TMP/reinstall-current.json" >/dev/null
ok "check-self-update reports up to date when already on reinstall-required version"
printf '0.2.0\n' > "$ROOT/VERSION"

# Remove the new metadata to model a legacy 0.2.0 updater. The root guard must
# still be rejected by the old archive allowlist before extraction or any swap.
write_su_manifest "0.2.1" "44.07.33.32" "$REINSTALL_URL" "$REINSTALL_SHA"
jq 'del(.requires_reinstall, .reinstall_instructions)' "$FIXTURES/nactopus-release.json" \
    > "$FIXTURES/nactopus-release.legacy.json"
mv "$FIXTURES/nactopus-release.legacy.json" "$FIXTURES/nactopus-release.json"
sign_su_manifest
: > "$TEST_TMP/reinstall-curl.log"
if env MOCK_CURL_LOG="$TEST_TMP/reinstall-curl.log" sh "$PKG_SCRIPT" self-update \
    >"$TEST_TMP/reinstall-legacy.out" 2>"$TEST_TMP/reinstall-legacy.err"; then
    fail_test "legacy-style updater accepted REINSTALL_REQUIRED.txt"
fi
grep -q 'Disallowed self-update archive entry: REINSTALL_REQUIRED.txt' \
    "$TEST_TMP/reinstall-legacy.err" || {
        cat "$TEST_TMP/reinstall-legacy.err" >&2
        fail_test "legacy-style refusal did not identify the reinstall guard"
    }
grep -q 'su-0.2.1-reinstall.tar.gz' "$TEST_TMP/reinstall-curl.log" ||
    fail_test "legacy-style refusal did not exercise archive validation"
ok "legacy-style archive validation refuses the reinstall guard"
assert_eq "$(cat "$ROOT/VERSION")" "0.2.0" "legacy guard refusal preserves VERSION"
assert_eq "$(cat "$ROOT/ui/app.qml")" "// old ui" "legacy guard refusal preserves UI"
assert_eq "$(sha256_of "$ROOT/daemon/nactopus-pkg.sh")" "$_daemon_before" "legacy guard refusal preserves daemon"
assert_eq "$(cat "$ROOT/packages/upgrade_sentinel/manifest.json")" "package sentinel" "legacy guard refusal preserves packages"
assert_eq "$(cat "$ROOT/config/upgrade_sentinel.json")" "configuration sentinel" "legacy guard refusal preserves configuration"
assert_eq "$(sha256_of "$ROOT/etc/sources.json")" "$_sources_before" "legacy guard refusal preserves sources"
assert_eq "$(cat "$ROOT/system/upgrade-sentinel")" "overlay sentinel" "legacy guard refusal preserves overlay scripts"
assert_eq "$(cat "$ROOT/pages/upgrade-sentinel")" "pages sentinel" "legacy guard refusal preserves generated pages"
assert_eq "$(cat "$UPGRADE_SENTINEL/INTERNET_0006SkinLogic.qml")" "stock sentinel" "legacy guard refusal preserves stock files"
rm -rf "$ROOT/packages/upgrade_sentinel"
rm -f "$ROOT/config/upgrade_sentinel.json" "$ROOT/state/upgrade-sentinel" \
    "$ROOT/system/upgrade-sentinel" "$ROOT/pages/upgrade-sentinel"
printf '0.2.1\n' > "$ROOT/VERSION"
rm -f "$RUN/self-update.json"

# Rollback on mid-swap failure (make target ui/new.qml a directory so swap fails after VERSION/ui/app.qml)
write_su_manifest "0.3.0" "44.07.33.32" "https://mock.local/su-0.3.0.tar.gz" "$SU_SHA" "Bug fixes"
sign_su_manifest
mkdir -p "$ROOT/ui/new.qml"
assert_fail "self-update rolls back on mid-swap failure" pkg self-update
rmdir "$ROOT/ui/new.qml"
assert_eq "$(cat "$ROOT/VERSION")" "0.2.1" "self-update rollback restored VERSION"
assert_eq "$(cat "$ROOT/ui/app.qml")" "// old ui" "self-update rollback restored ui/app.qml"
[ -z "$(ls -A "$RUN/stage" 2>/dev/null || true)" ] || fail_test "RAM stage dir not clean after self-update rollback"
ok "self-update rollback left zero staging leftovers"

# Valid self-update apply
pkg self-update | jq -e '.ok == true and .applied_version == "0.3.0"' >/dev/null
assert_eq "$(cat "$ROOT/VERSION")" "0.3.0" "self-update wrote new VERSION"
assert_eq "$(cat "$ROOT/ui/app.qml")" "// updated ui 0.3.0" "self-update updated ui/app.qml"
assert_eq "$(cat "$ROOT/ui/new.qml")" "// new screen 0.3.0" "self-update added ui/new.qml"
assert_eq "$(stat -c '%a' "$ROOT/daemon/nactopusd.sh" 2>/dev/null || stat -f '%Lp' "$ROOT/daemon/nactopusd.sh")" "755" "self-update preserved 0755 on daemon script"
assert_eq "$(stat -c '%a' "$ROOT/ui/app.qml" 2>/dev/null || stat -f '%Lp' "$ROOT/ui/app.qml")" "644" "self-update preserved 0644 on UI file"
[ -z "$(ls -A "$RUN/stage" 2>/dev/null || true)" ] || fail_test "RAM stage dir not clean after self-update success"
ok "self-update succeeded with zero staging leftovers"

# Reset VERSION back to 0.2.1 for daemon queue / boot-check / update_all tests
printf '0.2.1\n' > "$ROOT/VERSION"
rm -f "$RUN/self-update.json" "$RUN/boot-update-checked" "$RUN/update-prompt-dismissed"

echo "=== 8. Async queue, progress, update_all, boot check & non-blocking media IPC ==="
# Restore NACTOPUS_HARDWARE="vp2" (Section 4 unset it to test conf fallback to test_tag)
export NACTOPUS_HARDWARE="vp2"
# Prepare index with demo_pkg 1.0.0 and conflict_pkg (unused), then update demo_pkg to 1.1.0 later
write_index "1.0.0" "https://mock.local/demo_pkg-1.0.0.tar.gz" "$ARC_V1" "$PL_V1" "$SCHEMA_V1"
pkg uninstall demo_pkg >/dev/null 2>&1 || :
pkg uninstall good_pkg >/dev/null 2>&1 || :
pkg uninstall big_pkg >/dev/null 2>&1 || :
sync_pkg >/dev/null

# Start daemon with auto boot update check delay = 1s
MOCK_CURL_DELAY=2 NACTOPUS_BOOT_UPDATE_CHECK=1 NACTOPUS_BOOT_CHECK_DELAY=1 NACTOPUS_NO_REEXEC=1 \
    sh "$DAEMON_SCRIPT" >"$TEST_TMP/daemon2.out" 2>"$TEST_TMP/daemon2.err" &
DAEMON_PID=$!
wait_state '.daemon_alive == true' "second daemon startup"
# Wait for auto boot check to complete
for _t in $(seq 1 25); do
    [ -e "$RUN/boot-update-checked" ] && jq -e '.update_prompt.checked_this_boot == true and .self_update.available == true and .update_prompt.pending == true' "$state" >/dev/null && break
    sleep 1
done
jq -e '.update_prompt.checked_this_boot == true and .update_prompt.self_update.available == true and .update_prompt.pending == true and .update_prompt.total_count == 1' "$state" >/dev/null
ok "auto boot update check populated self_update and update_prompt"

# Dismiss prompt
printf '{"id":"dis-1","action":"dismiss_update_prompt"}\n' > "$RUN/req"
wait_state '.last_ack_id == "dis-1" and .update_prompt.dismissed == true and .update_prompt.pending == false' "dismiss_update_prompt IPC"
ok "dismiss_update_prompt cleared pending flag"

# Enqueue multiple jobs quickly while first runs; verify last_ack_id, queue, dedup, queue_cancel, non-blocking fetch_media
printf '{"id":"q-1","action":"enqueue","job_action":"install","package":"demo_pkg"}\n' > "$RUN/req"
wait_state '.last_ack_id == "q-1"' "enqueue q-1 acked"
printf '{"id":"q-dup","action":"enqueue","job_action":"install","package":"demo_pkg"}\n' > "$RUN/req"
wait_state '.last_ack_id == "q-dup"' "enqueue duplicate acked"
printf '{"id":"q-2","action":"enqueue","job_action":"install","package":"hung_pkg"}\n' > "$RUN/req"
wait_state '.last_ack_id == "q-2"' "enqueue q-2 acked"
printf '{"id":"q-3","action":"enqueue","job_action":"install","package":"big_pkg"}\n' > "$RUN/req"
wait_state '.last_ack_id == "q-3"' "enqueue q-3 acked"
# Cancel q-3 by job_id
printf '{"id":"q-cancel-1","action":"queue_cancel","job_id":"q-3"}\n' > "$RUN/req"
wait_state '.last_ack_id == "q-cancel-1" and ([.queue[] | select(.id == "q-3")] | length == 0)' "queue_cancel by job_id"
ok "enqueue dedup and queue_cancel by job_id"

# Non-blocking fetch_media while jobs execute (including coalesced concurrent request)
printf '{"id":"fm-ipc","action":"fetch_media","urls":["https://mock.local/img/1.png"]}\n' > "$RUN/req"
wait_state '.last_ack_id == "fm-ipc"' "fetch_media IPC acked immediately"
printf '{"id":"fm-ipc-2","action":"fetch_media","urls":["https://mock.local/img/2.png"]}\n' > "$RUN/req"
wait_state '.last_ack_id == "fm-ipc-2" and .last_request.ok == true' "coalesced fetch_media acked without error"
for _t in $(seq 1 20); do
    jq -e '(.media_cache | has("https://mock.local/img/1.png")) and (.media_cache | has("https://mock.local/img/2.png"))' "$state" >/dev/null && break
    sleep 1
done
jq -e '(.media_cache | has("https://mock.local/img/1.png")) and (.media_cache | has("https://mock.local/img/2.png"))' "$state" >/dev/null
ok "non-blocking fetch_media IPC coalesced and populated media_cache"

# Wait for queued installs (demo_pkg + hung_pkg) to finish
for _t in $(seq 1 30); do
    jq -e '.busy == false and (.queue | length == 0) and any(.installed[]; .id == "demo_pkg") and any(.installed[]; .id == "hung_pkg")' "$state" >/dev/null && break
    sleep 1
done
if ! jq -e '.busy == false and (.queue | length == 0) and any(.installed[]; .id == "demo_pkg") and any(.installed[]; .id == "hung_pkg") and (any(.installed[]; .id == "big_pkg") | not)' "$state" >/dev/null; then
    jq '{busy,active_job,queue,last_ack_id,last_request,last_status,installed:[.installed[].id]}' "$state" >&2
    cat "$TEST_TMP/daemon2.err" >&2 || :
    fail_test "async queue did not finish demo_pkg and hung_pkg"
fi
ok "async queue processed demo_pkg and hung_pkg sequentially and skipped cancelled big_pkg"

# Test queue_cancel clear-all on queued jobs while busy
printf '{"id":"slow-sync","action":"sync"}\n' > "$RUN/req"
for _t in $(seq 1 30); do
    jq -e '.busy == true' "$state" >/dev/null && break
    sleep 0.1
done
printf '{"id":"busy-direct","action":"status"}\n' > "$RUN/req"
wait_state '.last_ack_id == "busy-direct" and .last_request.ok == false and .last_request.error == "Another operation is in progress."' "direct action rejected while busy"
ok "direct action returns busy error without blocking"
wait_state '.busy == false' "wait after slow-sync"

# Test update_all: demo_pkg 1.0.0 -> 1.1.0 + self_update 0.2.1 -> 0.3.0 (self_update LAST)
write_index "1.1.0" "https://mock.local/demo_pkg-1.1.0.tar.gz" "$ARC_V2" "$PL_V2" "$SCHEMA_V2"
sign_official
rm -f "$RUN/update-prompt-dismissed"
printf '{"id":"bcu-1","action":"boot_check_updates"}\n' > "$RUN/req"
for _t in $(seq 1 25); do
    jq -e '.busy == false and .last_request.id == "bcu-1" and .last_request.ok == true and .update_prompt.pending == true and .update_prompt.total_count == 2' "$state" >/dev/null && break
    sleep 1
done
if ! jq -e '.busy == false and .last_request.id == "bcu-1" and .last_request.ok == true and .update_prompt.pending == true and .update_prompt.total_count == 2' "$state" >/dev/null; then
    jq '{busy,active_job,queue,last_ack_id,last_request,last_status,self_update,update_prompt}' "$state" >&2
    fail_test "boot_check_updates IPC failed"
fi
ok "boot_check_updates detected 1 package update + 1 self_update"

printf '{"id":"ua-1","action":"update_all","include_self":true}\n' > "$RUN/req"
wait_state '.last_ack_id == "ua-1" and .update_prompt.dismissed == true and .update_prompt.pending == false' "update_all acked and dismissed prompt"
for _t in $(seq 1 30); do
    jq -e '.busy == false and (.queue | length == 0) and (any(.installed[]; .id == "demo_pkg" and .version == "1.1.0")) and .nactopus_version == "0.3.0"' "$state" >/dev/null && break
    sleep 1
done
if ! jq -e '.busy == false and (.queue | length == 0) and (any(.installed[]; .id == "demo_pkg" and .version == "1.1.0")) and .nactopus_version == "0.3.0" and .self_update.applied_version == "0.3.0"' "$state" >/dev/null; then
    jq '{busy,active_job,queue,last_ack_id,last_request,last_status,nactopus_version,self_update,installed:[.installed[]|{id,version}]}' "$state" >&2
    fail_test "update_all did not complete"
fi
ok "update_all updated demo_pkg to 1.1.0 and applied self_update 0.3.0 last"

# Built-in Nactopus main source cannot be removed; official demo source can.
assert_fail "protect Nactopus main source" pkg source-remove nactopus
pkg source-disable official >/dev/null
pkg snapshot | jq -e 'any(.sources[]; .id=="official" and .enabled==false and .status=="disabled")' >/dev/null
ok "official demo source can be disabled"
pkg source-enable official >/dev/null
pkg source-remove official >/dev/null
pkg sources | jq -e 'length == 1 and .[0].id == "nactopus" and .[0].official == true and .[0].removable == false and .[0].kind == "self_update"' >/dev/null
ok "official demo source can be removed cleanly while Nactopus remains"

echo "=== 9. Signed daemon re-exec after 0.1.0 self-update ==="
kill "$DAEMON_PID" 2>/dev/null || :
wait "$DAEMON_PID" 2>/dev/null || :
DAEMON_PID=""
printf '0.1.0\n' > "$ROOT/VERSION"
REEXEC_SHA=$(build_self_update "$FIXTURES/su-0.2.0-reexec.tar.gz" "0.2.0" reexec)
write_su_manifest "0.2.0" "44.07.33.32" "https://mock.local/su-0.2.0-reexec.tar.gz" "$REEXEC_SHA" "Re-exec regression"
openssl rsa -in "$TEST_TMP/key" -pubout -out "$ROOT/etc/keys/nactopus.pub" 2>/dev/null
openssl dgst -sha256 -sign "$TEST_TMP/key" -out "$FIXTURES/nactopus-release.json.sig" "$FIXTURES/nactopus-release.json" 2>/dev/null
cp "$REPO_DIR/daemon/sources.sh" "$REPO_DIR/daemon/resolve.jq" "$ROOT/daemon/"
rm -f "$RUN/state.json" "$RUN/reexec-marker" "$RUN/self-update.json"
: > "$RUN/req"
: > "$TEST_TMP/reexec-curl.log"
NACTOPUS_NO_REEXEC=0 NACTOPUS_PKG="$ROOT/daemon/nactopus-pkg.sh" \
    MOCK_CURL_LOG="$TEST_TMP/reexec-curl.log" \
    sh "$DAEMON_SCRIPT" >"$TEST_TMP/daemon3.out" 2>"$TEST_TMP/daemon3.err" &
DAEMON_PID=$!
_w=0
while [ "$_w" -lt 100 ]; do
    if [ -f "$state" ] &&
        jq -e '.daemon_alive == true and .nactopus_version == "0.1.0" and .busy == false' "$state" >/dev/null 2>&1; then
        break
    fi
    sleep 0.2 2>/dev/null || sleep 1
    _w=$((_w + 1))
done
if ! jq -e '.daemon_alive == true and .nactopus_version == "0.1.0" and .busy == false' "$state" >/dev/null 2>&1; then
    cat "$TEST_TMP/daemon3.err" >&2 || :
    fail_test "re-exec regression daemon did not start on 0.1.0"
fi
printf '{"id":"reexec-0.1.0","action":"self_update"}\n' > "$RUN/req"
_w=0
while [ "$_w" -lt 150 ]; do
    if [ -s "$RUN/reexec-marker" ] && [ -f "$state" ] &&
        jq -e '.daemon_alive == true and .nactopus_version == "0.2.0" and .busy == false' "$state" >/dev/null 2>&1; then
        break
    fi
    sleep 0.2 2>/dev/null || sleep 1
    _w=$((_w + 1))
done
if [ ! -s "$RUN/reexec-marker" ]; then
    cat "$TEST_TMP/daemon3.err" >&2 || :
    [ ! -f "$state" ] || jq '{busy,last_request,last_result,nactopus_version}' "$state" >&2 || :
    fail_test "daemon did not re-exec the updated script"
fi
kill -0 "$DAEMON_PID" 2>/dev/null || fail_test "daemon exited instead of re-executing"
jq -e '.daemon_alive == true and .nactopus_version == "0.2.0" and .busy == false' "$state" >/dev/null ||
    fail_test "re-executed daemon did not publish 0.2.0 idle state"
ok "signed 0.1.0 self-update re-executed the swapped daemon script"
assert_eq "$(cat "$ROOT/VERSION")" "0.2.0" "re-exec self-update preserved upgraded VERSION"
grep -q '^https://mock.local/su-0.2.0-reexec.tar.gz$' "$TEST_TMP/reexec-curl.log" ||
    fail_test "re-exec self-update did not download its signed archive"
ok "re-exec self-update downloaded the signed archive"
[ -z "$(ls -A "$RUN/stage" 2>/dev/null || true)" ] || fail_test "re-exec self-update left staging files"
ok "re-exec self-update left zero staging leftovers"
kill "$DAEMON_PID" 2>/dev/null || :
wait "$DAEMON_PID" 2>/dev/null || :
DAEMON_PID=""
rm -f "$ROOT/etc/keys/nactopus.pub" "$FIXTURES/nactopus-release.json.sig"

# Final minimal NAND audit
[ ! -d "$ROOT/backups" ] || fail_test "NAND audit: \$ROOT/backups exists"
[ ! -d "$ROOT/cache" ] || fail_test "NAND audit: \$ROOT/cache exists"
_nand_logs=$(find "$ROOT" -name '*.log' 2>/dev/null || true)
[ -z "$_nand_logs" ] || fail_test "NAND audit: found log files under \$ROOT: $_nand_logs"
[ -f "$RUN/sources-status.json" ] && [ -f "$RUN/cache/index.json" ] || fail_test "NAND audit: missing RAM caches under \$RUN"
ok "final minimal NAND audit passed (no backups, cache, or .log under \$ROOT)"

printf '\nALL TESTS PASSED (%d assertions)\n' "$PASS"
