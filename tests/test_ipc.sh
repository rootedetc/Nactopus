#!/bin/sh
# IPC contract tests for daemon/nactopusd.sh.
# Uses a deterministic mock package engine to verify request mapping, gated
# mutations, structured last_result, queueing, and worker supervision.
set -eu

REPO_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
JQ=jq
DAEMON_SCRIPT="$REPO_DIR/daemon/nactopusd.sh"

TEST_TMP=$(mktemp -d "${TMPDIR:-/tmp}/nactopus-ipc-test.XXXXXX")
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

assert_contains() {
    if ! grep -F -- "$2" "$1" >/dev/null 2>&1; then
        fail_test "$3 (missing '$2' in $1)"
    fi
    ok "$3"
}

assert_not_contains() {
    if grep -F -- "$2" "$1" >/dev/null 2>&1; then
        fail_test "$3 (unexpected '$2' in $1)"
    fi
    ok "$3"
}

ROOT="$TEST_TMP/root"
RUN="$TEST_TMP/run"
MOCK_DIR="$TEST_TMP/mock"
MOCK_LOG="$TEST_TMP/mock-calls.log"
STATE="$RUN/state.json"
mkdir -p "$ROOT/bin" "$ROOT/etc" "$ROOT/daemon" "$ROOT/config" "$ROOT/packages" "$RUN" "$MOCK_DIR"
cp "$DAEMON_SCRIPT" "$ROOT/daemon/nactopusd.sh"
cp "$REPO_DIR/daemon/sources.sh" "$ROOT/daemon/sources.sh"
cp "$REPO_DIR/etc/sources.json" "$ROOT/etc/sources.json"
chmod 755 "$ROOT/daemon/nactopusd.sh"
printf '0.2.1\n' > "$ROOT/VERSION"
: > "$MOCK_LOG"

# Disposable public keys for optional manual PEM provisioning tests.
openssl genrsa -out "$TEST_TMP/pem-key-a.pem" 2048 >/dev/null 2>&1
openssl rsa -in "$TEST_TMP/pem-key-a.pem" -pubout -out "$TEST_TMP/pem-a.pub" >/dev/null 2>&1
openssl genrsa -out "$TEST_TMP/pem-key-b.pem" 2048 >/dev/null 2>&1
openssl rsa -in "$TEST_TMP/pem-key-b.pem" -pubout -out "$TEST_TMP/pem-b.pub" >/dev/null 2>&1
PEM_A=$(cat "$TEST_TMP/pem-a.pub")
PEM_B=$(cat "$TEST_TMP/pem-b.pub")
FP_PEM_A=$(openssl pkey -pubin -in "$TEST_TMP/pem-a.pub" -outform DER 2>/dev/null | openssl dgst -sha256 2>/dev/null | sed 's/^.*= //' | tr 'A-F' 'a-f')
FP_PEM_B=$(openssl pkey -pubin -in "$TEST_TMP/pem-b.pub" -outform DER 2>/dev/null | openssl dgst -sha256 2>/dev/null | sed 's/^.*= //' | tr 'A-F' 'a-f')

export NACTOPUS_ROOT="$ROOT"
export NACTOPUS_RUN="$RUN"
export MOCK_DIR
export MOCK_LOG
export NACTOPUS_FIRMWARE="44.07.33.32"
export NACTOPUS_HARDWARE="vp2"
export NACTOPUS_WAVE="Wave 4"
export NACTOPUS_BOOT_UPDATE_CHECK=0
export NACTOPUS_NO_REEXEC=1

MOCK_PKG="$TEST_TMP/mock-pkg.sh"
export NACTOPUS_PKG="$MOCK_PKG"

cat > "$MOCK_PKG" <<'MOCK'
#!/bin/sh
# Deterministic mock CLI for IPC contract tests.
printf '%s' "$*" >> "$MOCK_LOG"
printf '\n' >> "$MOCK_LOG"
if [ -n "${NACTOPUS_IPC_PEM_MODE:-}" ]; then
    printf 'PEM-ENV %s %s %s\n' "${1:-}" "$NACTOPUS_IPC_PEM_MODE" "$NACTOPUS_SOURCES_HELPER" >> "$MOCK_LOG"
fi

respond() {
    _name=$1
    if [ -f "$MOCK_DIR/$_name.out" ]; then cat "$MOCK_DIR/$_name.out"; fi
    if [ -f "$MOCK_DIR/$_name.err" ]; then cat "$MOCK_DIR/$_name.err" >&2; fi
    if [ -f "$MOCK_DIR/$_name.rc" ]; then
        IFS= read -r _rc < "$MOCK_DIR/$_name.rc" || _rc=1
        exit "$_rc"
    fi
    exit 0
}

cmd=${1:-}
[ $# -gt 0 ] && shift
case $cmd in
    boot-init)
        printf '{"ok":true,"command":"boot-init"}\n' ;;
    snapshot)
        if [ -f "$MOCK_DIR/slow_snapshot" ]; then
            sleep 2
        fi
        if [ -f "$MOCK_DIR/snapshot.json" ]; then
            if [ -e "$NACTOPUS_RUN/update-prompt-dismissed" ]; then
                jq '.update_prompt.dismissed = true | .update_prompt.pending = false' "$MOCK_DIR/snapshot.json"
            else
                cat "$MOCK_DIR/snapshot.json"
            fi
        else
            cat <<'JSON'
{"online":true,"daemon_alive":true,"nactopus_version":"0.2.1","nand_minimal":true,"repo_url":"","device":{"wave":"Wave 4","firmware":"44.07.33.32","hardware":["vp2"]},"rescue":{"available":false,"backup_available":false,"boot_count":0,"overlay_disabled":false,"tweaks_disabled":false,"last_backup":"Disabled (minimal NAND)","partition_ok":true},"last_ack_id":"","active_job":null,"queue":[],"self_update":{"current_version":"0.2.1","available":false,"version":"","changelog":"","requires_reboot":false,"checked":false,"applied_version":"","error":""},"update_prompt":{"pending":false,"dismissed":false,"checked_this_boot":false,"self_update":{"available":false,"version":"","changelog":""},"package_updates":[],"total_count":0},"media_cache":{},"sources":[{"id":"official","name":"Official","url":"https://example.invalid/nactopus.json","official":true,"verified":true,"enabled":true,"status":"synced"}],"catalog":[],"installed":[{"id":"hello","version":"1.0.0","enabled":true,"quarantined":false,"compatible":true,"compat_reason":""}]}
JSON
        fi ;;
    source-preview)
        respond source-preview ;;
    source-confirm)
        respond source-confirm ;;
    source-add)
        respond source-add ;;
    plan)
        if [ -f "$MOCK_DIR/plan_unknown" ]; then
            printf 'Unknown command.\n' >&2
            exit 1
        fi
        respond plan ;;
    apply-plan)
        printf '%s' "${1:-}" >> "$MOCK_DIR/applied.tokens"
        printf '\n' >> "$MOCK_DIR/applied.tokens"
        respond apply-plan ;;
    install|update|uninstall|enable|disable)
        respond legacy ;;
    sync)
        if [ -f "$MOCK_DIR/spawn_child" ]; then
            (sleep 30) &
            printf '%s\n' "$!" > "$MOCK_DIR/child.pid"
            wait
        elif [ -f "$MOCK_DIR/slow_sync" ]; then
            sleep 3
        fi
        respond sync ;;
    status)
        respond status ;;
    set-config-json)
        if [ -f "$MOCK_DIR/set-config-fail" ]; then
            printf 'Settings apply failed.\n' >&2
            exit 1
        fi
        _pkg=${1:-} _vals=${2:-}
        _cfg=$NACTOPUS_ROOT/config/$_pkg.json
        jq --argjson u "$_vals" '. + $u' "$_cfg" > "$_cfg.tmp.$$" &&
            mv -f "$_cfg.tmp.$$" "$_cfg" || exit 1
        printf '{"ok":true,"id":"%s","command":"set-config-json"}\n' "$_pkg" ;;
    clear-media)
        respond clear-media ;;
    prepare-launch|release-launch|heartbeat-launch)
        respond "$cmd" ;;
    fetch-media)
        respond fetch-media ;;
    fetch-directory)
        respond fetch-directory ;;
    *)
        respond "default" ;;
esac
MOCK
chmod 755 "$MOCK_PKG"

# Stale worker lock from a dead PID must be reclaimed.
mkdir -p "$RUN/worker.lock"
printf '999999\n' > "$RUN/worker.lock/pid"

sh "$DAEMON_SCRIPT" >"$TEST_TMP/daemon.out" 2>"$TEST_TMP/daemon.err" &
DAEMON_PID=$!

wait_for() {
    _filter=$1
    _desc=$2
    _limit=${3:-100}
    _i=0
    while [ "$_i" -lt "$_limit" ]; do
        if [ -f "$STATE" ] && jq -e "$_filter" "$STATE" >/dev/null 2>&1; then
            return 0
        fi
        sleep 0.2 2>/dev/null || sleep 1
        _i=$((_i + 1))
    done
    if [ -f "$STATE" ]; then cat "$STATE" >&2; fi
    cat "$TEST_TMP/daemon.err" >&2 || :
    fail_test "$_desc"
}

wait_launch_result() {
    _token=$1
    _filter=$2
    _desc=$3
    _file="$RUN/launch-results/$_token.json"
    _i=0
    while [ "$_i" -lt 100 ]; do
        if [ -f "$_file" ] && jq -e "$_filter" "$_file" >/dev/null 2>&1; then
            return 0
        fi
        sleep 0.2 2>/dev/null || sleep 1
        _i=$((_i + 1))
    done
    [ ! -f "$_file" ] || cat "$_file" >&2
    cat "$TEST_TMP/daemon.err" >&2 || :
    fail_test "$_desc"
}

send_req() {
    printf '%s\n' "$1" > "$RUN/req"
}

clear_mock_response() {
    rm -f "$MOCK_DIR/$1.out" "$MOCK_DIR/$1.err" "$MOCK_DIR/$1.rc"
}

set_mock_ok() {
    printf '%s\n' "$2" > "$MOCK_DIR/$1.out"
    rm -f "$MOCK_DIR/$1.err" "$MOCK_DIR/$1.rc"
}

set_mock_fail() {
    printf '%s\n' "$2" > "$MOCK_DIR/$1.out"
    printf '%s\n' "$3" > "$MOCK_DIR/$1.err"
    printf '%s\n' "$4" > "$MOCK_DIR/$1.rc"
}

FP="0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

echo "=== 1. Startup snapshot and legacy compatibility ==="
wait_for '.daemon_alive == true and .last_request.id == ""' "daemon startup"
_mode=$(stat -f '%Lp' "$STATE" 2>/dev/null || stat -c '%a' "$STATE")
assert_eq "$_mode" "644" "state.json mode 0644"
assert_eq "$(jq -c '.last_result' "$STATE")" "null" "initial last_result is null"
jq -e '.last_request == {id:"",action:"",ok:true,error:""}' "$STATE" >/dev/null
ok "legacy last_request shape preserved"
jq -e '.sources[0] | .stale == false and .last_success == null and .last_attempt == null and .error_code == null and .http_status == null' "$STATE" >/dev/null
ok "source row enrichment defaults present"
jq -e '.sources[0] | .install_allowed == false and .trusted_unsigned == false' "$STATE" >/dev/null
ok "source row trust policy defaults present"
jq -e '.installed[0] | .launchable == false and .entrypoint == null' "$STATE" >/dev/null
ok "installed row launch fields default present"

cat > "$MOCK_DIR/snapshot.json" <<'JSON'
{"online":true,"daemon_alive":true,"nactopus_version":"0.2.1","nand_minimal":true,"repo_url":"","device":{"wave":"Wave 4","firmware":"44.07.33.32","hardware":["vp2"]},"rescue":{"available":false,"backup_available":false,"boot_count":0,"overlay_disabled":false,"tweaks_disabled":false,"last_backup":"Disabled (minimal NAND)","partition_ok":true},"last_ack_id":"","active_job":null,"queue":[],"self_update":{"current_version":"0.2.1","available":false,"version":"","changelog":"","requires_reboot":false,"checked":false,"applied_version":"","error":""},"update_prompt":{"pending":false,"dismissed":false,"checked_this_boot":false,"self_update":{"available":false,"version":"","changelog":""},"package_updates":[],"total_count":0},"media_cache":{},"sources":[{"id":"official","name":"Official","url":"https://example.invalid/nactopus.json","official":true,"verified":true,"install_allowed":true,"trusted_unsigned":true,"enabled":true,"status":"stale","stale":true,"last_success":"2026-12-30T00:00:00Z","last_attempt":"2026-12-30T00:01:00Z","error_code":"timeout","http_status":null}],"catalog":[],"installed":[{"id":"hello","version":"1.0.0","enabled":true,"quarantined":false,"compatible":true,"compat_reason":"","launchable":true,"entrypoint":"payload/Main.qml"}]}
JSON
set_mock_ok status '{"ok":true,"command":"status"}'
send_req '{"id":"legacy-status","action":"status","package":""}'
wait_for '.busy == false and .last_result != null and .last_result.id == "legacy-status"' "legacy status completion"
jq -e '.last_result.ok == true and .last_result.code == "ok" and .last_result.message == "" and (.last_result.data | type) == "object"' "$STATE" >/dev/null
ok "legacy action populates last_result"
jq -e '.last_request == {id:"legacy-status",action:"status",ok:true,error:""}' "$STATE" >/dev/null
ok "legacy last_request remains unchanged"
jq -e '.sources[0] | .stale == true and .last_success == "2026-12-30T00:00:00Z" and .error_code == "timeout" and .http_status == null' "$STATE" >/dev/null
ok "source row enrichment values preserved"
jq -e '.sources[0] | .install_allowed == true and .trusted_unsigned == true' "$STATE" >/dev/null
ok "source install_allowed and trusted_unsigned booleans preserved"
jq -e '.installed[0] | .launchable == true and .entrypoint == "payload/Main.qml"' "$STATE" >/dev/null
ok "installed row launch values preserved"

echo "=== 1b. Dedicated content-generation launch IPC ==="
LAUNCH_GEN=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
set_mock_ok prepare-launch "{\"ok\":true,\"code\":\"ok\",\"message\":\"\",\"data\":{\"token\":\"lease-ipc\",\"package\":\"hello\",\"entrypoint\":\"payload/Main.qml\",\"generation\":\"$LAUNCH_GEN\",\"payload_sha256\":\"$LAUNCH_GEN\",\"manifest_sha256\":\"$LAUNCH_GEN\",\"url\":\"file:///tmp/nactopus/launch/hello-$LAUNCH_GEN/package/hello/payload/Main.qml\"}}"
printf '%s\n' '{"id":"prepare-lease-ipc","action":"prepare_launch","token":"lease-ipc","package":"hello"}' > "$RUN/launch-req"
wait_launch_result lease-ipc '.id == "lease-ipc" and .ok == true and .data.generation == "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" and (.created | type) == "number"' "prepare_launch result"
assert_contains "$MOCK_LOG" "prepare-launch lease-ipc hello" "prepare_launch maps to package engine"
assert_eq "$(jq -r '.last_result.id' "$STATE")" "legacy-status" "launch result does not overwrite Store last_result"
assert_eq "$(jq -r '.last_request.id' "$STATE")" "legacy-status" "launch worker does not overwrite Store last_request"
_launch_calls=$(grep -c '^prepare-launch lease-ipc hello$' "$MOCK_LOG" || :)
printf '%s\n' '{"id":"prepare-lease-ipc","action":"prepare_launch","token":"lease-ipc","package":"hello"}' > "$RUN/launch-req"
sleep 2
assert_eq "$(grep -c '^prepare-launch lease-ipc hello$' "$MOCK_LOG" || :)" "$_launch_calls" "duplicate completed launch token is idempotent"
printf '%s\n' '{"id":"prepare-lease-evil","action":"prepare_launch","token":"lease-evil","package":"hello","generation":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"}' > "$RUN/launch-req"
wait_launch_result lease-evil '.ok == false and .code == "invalid_input"' "client generation rejection"
assert_not_contains "$MOCK_LOG" "prepare-launch lease-evil" "client generation never reaches package engine"
printf '%s\n' '{"id":"heartbeat-lease-ipc-1","action":"heartbeat_launch","token":"lease-ipc"}' > "$RUN/launch-req"
_i=0
while [ "$_i" -lt 50 ] && ! grep -q '^heartbeat-launch lease-ipc$' "$MOCK_LOG" 2>/dev/null; do
    sleep 0.2 2>/dev/null || sleep 1
    _i=$((_i + 1))
done
assert_contains "$MOCK_LOG" "heartbeat-launch lease-ipc" "heartbeat uses dedicated launcher channel"
set_mock_ok release-launch '{"ok":true,"code":"ok","message":"","data":{}}'
printf '%s\n' '{"id":"release-lease-ipc-1","action":"release_launch","token":"lease-ipc"}' > "$RUN/launch-req"
_i=0
while [ "$_i" -lt 50 ] && [ -f "$RUN/launch-results/lease-ipc.json" ]; do
    sleep 0.2 2>/dev/null || sleep 1
    _i=$((_i + 1))
done
[ ! -f "$RUN/launch-results/lease-ipc.json" ] || fail_test "release_launch did not remove its result"
assert_contains "$MOCK_LOG" "release-launch lease-ipc" "release_launch maps to package engine"
assert_eq "$(jq -r '.last_result.id' "$STATE")" "legacy-status" "launch release preserves Store result"
rm -f "$RUN/launch-results/lease-evil.json"
clear_mock_response prepare-launch
clear_mock_response release-launch
clear_mock_response heartbeat-launch

_count_before=$(grep -c '^status ' "$MOCK_LOG" || :)
send_req '{"id":"legacy-status","action":"nonexistent_action"}'
sleep 2
assert_eq "$(jq -r '.last_request.action' "$STATE")" "status" "duplicate request id ignored"
assert_eq "$(jq -r '.last_result.id' "$STATE")" "legacy-status" "duplicate request preserves last_result"
assert_eq "$(grep -c '^status ' "$MOCK_LOG" || :)" "$_count_before" "duplicate request not dispatched"

python3 -c 'print("{\"id\":\"too-big\",\"action\":\"status\",\"pad\":\"" + "a"*17000 + "\"}")' > "$RUN/req"
wait_for '.last_result != null and .last_result.id == "" and .last_request.error == "Request too large."' "oversized request rejection"
jq -e '.last_result.ok == false and .last_result.code == "invalid_input" and .last_result.message == "Request too large." and (.last_result.data | type) == "object"' "$STATE" >/dev/null
ok "oversized request returns structured invalid_input"

printf '{}{}\n' > "$RUN/req"
wait_for '.last_request.error == "Malformed JSON request."' "malformed request rejection" 120
jq -e '.last_result.id == "" and .last_result.ok == false and .last_result.code == "invalid_input"' "$STATE" >/dev/null
ok "malformed request returns structured invalid_input"
clear_mock_response status

echo "=== 2. Source preview and source confirmation ==="
set_mock_ok source-preview "{\"preview_token\":\"ptok_1\",\"url\":\"https://github.com/owner/repo/releases/latest/download/nactopus.json\",\"name\":\"Demo Repo\",\"count\":2,\"fingerprint\":\"$FP\",\"verified\":true}"
send_req '{"id":"sp-1","action":"source_preview","url":"owner/repo"}'
wait_for '.busy == false and .last_result != null and .last_result.id == "sp-1"' "source_preview"
jq -e --arg fp "$FP" '.last_result.ok == true and .last_result.code == "ok" and .last_result.data.preview_token == "ptok_1" and .last_result.data.name == "Demo Repo" and .last_result.data.count == 2 and .last_result.data.fingerprint == $fp and .last_result.data.verified == true and (.last_result.data.url | endswith("/nactopus.json"))' "$STATE" >/dev/null
ok "source_preview returns required preview data"
assert_contains "$MOCK_LOG" "source-preview owner/repo" "source_preview maps to source-preview CLI"

set_mock_fail source-preview '{"ok":false,"code":"not_found","message":"Catalog not found.","data":{"http_status":404}}' '' 1
send_req '{"id":"sp-2","action":"source_preview","url":"owner/missing"}'
wait_for '.busy == false and .last_result != null and .last_result.id == "sp-2"' "source_preview failure"
jq -e '.last_result.ok == false and .last_result.code == "not_found" and .last_result.message == "Catalog not found." and .last_result.data.http_status == 404' "$STATE" >/dev/null
assert_eq "$(jq -r '.last_request.error' "$STATE")" "Catalog not found." "source_preview failure populates last_request error"
_preview_calls=$(grep -c '^source-preview ' "$MOCK_LOG" || :)
send_req '{"id":"sp-bad","action":"source_preview","url":""}'
wait_for '.last_result != null and .last_result.id == "sp-bad"' "source_preview validation"
jq -e '.last_result.ok == false and .last_result.code == "invalid_input" and (.last_result.data | type) == "object"' "$STATE" >/dev/null
assert_eq "$(grep -c '^source-preview ' "$MOCK_LOG")" "$_preview_calls" "invalid source_preview does not call CLI"

send_req "{\"id\":\"sa-bad\",\"action\":\"source_add\",\"url\":\"owner/repo\",\"preview_token\":\"ptok_1\",\"fingerprint\":\"abc\"}"
wait_for '.last_result != null and .last_result.id == "sa-bad"' "source_add fingerprint validation"
jq -e '.last_result.ok == false and .last_result.code == "invalid_input"' "$STATE" >/dev/null
assert_not_contains "$MOCK_LOG" "source-confirm " "invalid source_add approval does not call source-confirm"

set_mock_ok source-confirm "{\"ok\":true,\"code\":\"ok\",\"message\":\"\",\"data\":{\"source_id\":\"demo\",\"url\":\"https://github.com/owner/repo/releases/latest/download/nactopus.json\",\"name\":\"Demo Repo\",\"fingerprint\":\"$FP\"}}"
send_req "{\"id\":\"sa-1\",\"action\":\"source_add\",\"url\":\"owner/repo\",\"preview_token\":\"ptok_1\",\"fingerprint\":\"$FP\"}"
wait_for '.busy == false and .last_result != null and .last_result.id == "sa-1"' "source_add confirmed"
jq -e '.last_result.ok == true and .last_result.code == "ok" and .last_result.data.source_id == "demo"' "$STATE" >/dev/null
assert_contains "$MOCK_LOG" "source-confirm owner/repo ptok_1 $FP" "source_add approval maps to source-confirm CLI"

# A single-use confirmation token must be rechecked by the CLI, not cached by IPC.
set_mock_fail source-confirm '{"ok":false,"code":"invalid_input","message":"Preview token already used.","data":{}}' '' 1
send_req "{\"id\":\"sa-2\",\"action\":\"source_add\",\"url\":\"owner/repo\",\"preview_token\":\"ptok_1\",\"fingerprint\":\"$FP\"}"
wait_for '.busy == false and .last_result != null and .last_result.id == "sa-2"' "source_add token recheck"
jq -e '.last_result.ok == false and .last_result.code == "invalid_input" and .last_result.message == "Preview token already used."' "$STATE" >/dev/null
ok "source confirmation errors propagate from CLI"

set_mock_ok source-add '{"ok":true,"source_id":"legacy","name":"Legacy","url":"https://github.com/old/repo/releases/latest/download/nactopus.json"}'
send_req '{"id":"sa-legacy","action":"source_add","url":"https://github.com/old/repo","name":"Old Name"}'
wait_for '.busy == false and .last_result != null and .last_result.id == "sa-legacy"' "legacy source_add"
jq -e '.last_result.ok == true and .last_result.code == "ok" and .last_result.data.source_id == "legacy"' "$STATE" >/dev/null
assert_contains "$MOCK_LOG" "source-add https://github.com/old/repo Old Name" "legacy source_add maps to source-add CLI"
clear_mock_response source-preview
clear_mock_response source-confirm
clear_mock_response source-add

echo "=== 2b. Optional PEM for source preview and confirm ==="
_pem_prev_before=$(grep -c '^source-preview ' "$MOCK_LOG" || :)
send_req '{"id":"pem-bad1","action":"source_preview","url":"owner/repo","pem":"not a public key"}'
wait_for '.last_result != null and .last_result.id == "pem-bad1"' "invalid pem rejection"
jq -e '.last_result.ok == false and .last_result.code == "invalid_input" and (.last_result.message | test("PEM"))' "$STATE" >/dev/null
assert_eq "$(grep -c '^source-preview ' "$MOCK_LOG" || :)" "$_pem_prev_before" "invalid pem never reaches CLI"
send_req '{"id":"pem-bad2","action":"source_preview","url":"owner/repo","pem":123}'
wait_for '.last_result != null and .last_result.id == "pem-bad2"' "non-string pem rejection"
jq -e '.last_result.ok == false and .last_result.code == "invalid_input"' "$STATE" >/dev/null
_status_calls=$(grep -c '^status ' "$MOCK_LOG" || :)
send_req '{"id":"pem-bad3","action":"status","package":"","pem":"x"}'
wait_for '.last_result != null and .last_result.id == "pem-bad3"' "pem on unsupported action"
jq -e '.last_result.ok == false and .last_result.code == "invalid_input"' "$STATE" >/dev/null
assert_eq "$(grep -c '^status ' "$MOCK_LOG" || :)" "$_status_calls" "pem on unsupported action does not call CLI"

set_mock_ok source-preview "{\"preview_token\":\"ptok_pem\",\"url\":\"https://github.com/owner/repo/releases/latest/download/nactopus.json\",\"name\":\"Manual Repo\",\"count\":1,\"fingerprint\":\"$FP_PEM_A\",\"verified\":true}"
"$JQ" -cn --arg id "pem-preview" --arg pem "$PEM_A" '{id:$id,action:"source_preview",url:"owner/repo",pem:$pem}' > "$RUN/req"
wait_for '.busy == false and .last_result != null and .last_result.id == "pem-preview"' "pem source_preview"
jq -e --arg fp "$FP_PEM_A" '.last_result.ok == true and .last_result.code == "ok" and .last_result.data.verified == true and .last_result.data.fingerprint == $fp' "$STATE" >/dev/null
assert_contains "$MOCK_LOG" "PEM-ENV source-preview preview" "source_preview with pem uses preview shim"
assert_contains "$MOCK_LOG" "pem-sources-shim.sh" "source_preview with pem passes helper shim"

mkdir -p "$RUN/source-tokens"
"$JQ" -cn --arg id "owner_repo" '{source_id:$id}' > "$RUN/source-tokens/ptok_pem.json"
"$JQ" -cn --arg id "fail_src" '{source_id:$id}' > "$RUN/source-tokens/ptok_pem_fail.json"
rm -rf "$ROOT/etc/keys"
set_mock_ok source-confirm "{\"ok\":true,\"code\":\"ok\",\"message\":\"\",\"data\":{\"source_id\":\"owner_repo\",\"url\":\"https://github.com/owner/repo/releases/latest/download/nactopus.json\",\"name\":\"Manual Repo\",\"fingerprint\":\"$FP_PEM_A\"}}"
"$JQ" -cn --arg id "pem-confirm" --arg pem "$PEM_A" --arg fp "$FP_PEM_A" '{id:$id,action:"source_add",url:"owner/repo",preview_token:"ptok_pem",fingerprint:$fp,pem:$pem}' > "$RUN/req"
wait_for '.busy == false and .last_result != null and .last_result.id == "pem-confirm"' "pem source_add confirmation"
jq -e '.last_result.ok == true and .last_result.data.source_id == "owner_repo"' "$STATE" >/dev/null
[ -f "$ROOT/etc/keys/owner_repo.pub" ] || fail_test "approved pem source did not pin key"
_pin_fp=$(openssl pkey -pubin -in "$ROOT/etc/keys/owner_repo.pub" -outform DER 2>/dev/null | openssl dgst -sha256 2>/dev/null | sed 's/^.*= //' | tr 'A-F' 'a-f')
assert_eq "$_pin_fp" "$FP_PEM_A" "approved pem source pins supplied key"

set_mock_ok source-confirm '{"ok":true,"code":"ok","message":"","data":{}}'
_confirm_before=$(grep -c '^source-confirm ' "$MOCK_LOG" || :)
"$JQ" -cn --arg id "pem-keychange" --arg pem "$PEM_B" --arg fp "$FP_PEM_B" '{id:$id,action:"source_add",url:"owner/repo",preview_token:"ptok_pem",fingerprint:$fp,pem:$pem}' > "$RUN/req"
wait_for '.busy == false and .last_result != null and .last_result.id == "pem-keychange"' "pem key change rejection"
jq -e '.last_result.ok == false and .last_result.code == "key_changed"' "$STATE" >/dev/null
assert_eq "$(grep -c '^source-confirm ' "$MOCK_LOG" || :)" "$_confirm_before" "conflicting pem rejected before CLI"
_prev_before=$(grep -c '^source-preview ' "$MOCK_LOG" || :)
"$JQ" -cn --arg id "pem-preview-keychange" --arg pem "$PEM_B" '{id:$id,action:"source_preview",url:"owner/repo",pem:$pem}' > "$RUN/req"
wait_for '.busy == false and .last_result != null and .last_result.id == "pem-preview-keychange"' "pem preview key change rejection"
jq -e '.last_result.ok == false and .last_result.code == "key_changed"' "$STATE" >/dev/null
assert_eq "$(grep -c '^source-preview ' "$MOCK_LOG" || :)" "$_prev_before" "conflicting pem preview rejected before CLI"

set_mock_fail source-confirm '{"ok":false,"code":"invalid_token","message":"Preview token is invalid or already used.","data":{}}' '' 1
"$JQ" -cn --arg id "pem-confirm-fail" --arg pem "$PEM_A" --arg fp "$FP_PEM_A" '{id:$id,action:"source_add",url:"owner/repo",preview_token:"ptok_pem_fail",fingerprint:$fp,pem:$pem}' > "$RUN/req"
wait_for '.busy == false and .last_result != null and .last_result.id == "pem-confirm-fail"' "failed pem confirmation cleanup"
jq -e '.last_result.ok == false and .last_result.code == "invalid_token"' "$STATE" >/dev/null
[ ! -e "$ROOT/etc/keys/fail_src.pub" ] || fail_test "failed pem confirmation left pin behind"
ok "failed pem confirmation removes temporary pin"

set_mock_ok source-add '{"ok":true,"source_id":"legacy_manual","name":"Legacy Manual","url":"https://github.com/legacy/manual/releases/latest/download/nactopus.json"}'
"$JQ" -cn --arg id "pem-legacy-add" --arg pem "$PEM_A" '{id:$id,action:"source_add",url:"https://github.com/legacy/manual",pem:$pem}' > "$RUN/req"
wait_for '.busy == false and .last_result != null and .last_result.id == "pem-legacy-add"' "legacy source_add with pem"
jq -e '.last_result.ok == true and .last_result.code == "ok"' "$STATE" >/dev/null
[ -f "$ROOT/etc/keys/legacy_manual.pub" ] || fail_test "legacy source_add with pem did not pin key"
_legacy_fp=$(openssl pkey -pubin -in "$ROOT/etc/keys/legacy_manual.pub" -outform DER 2>/dev/null | openssl dgst -sha256 2>/dev/null | sed 's/^.*= //' | tr 'A-F' 'a-f')
assert_eq "$_legacy_fp" "$FP_PEM_A" "legacy source_add with pem provisions supplied key"
clear_mock_response source-preview
clear_mock_response source-confirm
clear_mock_response source-add

echo "=== 2c. Optional unsigned source trust and reapproval ==="
_confirm_unsigned_before=$(grep -c '^source-confirm ' "$MOCK_LOG" || :)

send_req '{"id":"tu-bad1","action":"source_add","url":"owner/repo","preview_token":"ptok_1","trust_unsigned":"yes"}'
wait_for '.last_result != null and .last_result.id == "tu-bad1"' "trust_unsigned non-boolean rejection"
jq -e '.last_result.ok == false and .last_result.code == "invalid_input" and (.last_result.message | test("trust_unsigned"))' "$STATE" >/dev/null
ok "non-boolean trust_unsigned rejected"

send_req '{"id":"tu-bad2","action":"status","package":"","trust_unsigned":true}'
wait_for '.last_result != null and .last_result.id == "tu-bad2"' "trust_unsigned unsupported action"
jq -e '.last_result.ok == false and .last_result.code == "invalid_input"' "$STATE" >/dev/null

send_req '{"id":"tu-bad3","action":"source_preview","url":"owner/repo","trust_unsigned":true}'
wait_for '.last_result != null and .last_result.id == "tu-bad3"' "trust_unsigned on preview"
jq -e '.last_result.ok == false and .last_result.code == "invalid_input"' "$STATE" >/dev/null

send_req '{"id":"tu-bad4","action":"source_add","url":"owner/repo","trust_unsigned":true}'
wait_for '.last_result != null and .last_result.id == "tu-bad4"' "trust_unsigned missing preview token"
jq -e '.last_result.ok == false and .last_result.code == "invalid_input" and (.last_result.message | test("preview_token"))' "$STATE" >/dev/null
assert_eq "$(grep -c '^source-confirm ' "$MOCK_LOG" || :)" "$_confirm_unsigned_before" "invalid trust_unsigned requests never reach CLI"

# Signed approvals remain pinned: an explicit trust_unsigned:false flag still
# uses the normal fingerprint confirmation path.
set_mock_ok source-confirm "{\"ok\":true,\"code\":\"ok\",\"message\":\"\",\"data\":{\"source_id\":\"signed_flag\",\"verified\":true,\"fingerprint\":\"$FP\"}}"
send_req "{\"id\":\"tu-signed-false\",\"action\":\"source_add\",\"url\":\"owner/signed\",\"preview_token\":\"ptok_signed_false\",\"fingerprint\":\"$FP\",\"trust_unsigned\":false}"
wait_for '.busy == false and .last_result != null and .last_result.id == "tu-signed-false"' "signed source_add with trust_unsigned false"
jq -e '.last_result.ok == true and .last_result.data.source_id == "signed_flag"' "$STATE" >/dev/null
assert_contains "$MOCK_LOG" "source-confirm owner/signed ptok_signed_false $FP" "trust_unsigned false preserves signed fingerprint confirmation"
assert_not_contains "$MOCK_LOG" "source-confirm owner/signed ptok_signed_false --trust-unsigned" "signed confirmation does not use --trust-unsigned"

set_mock_ok source-confirm '{"ok":true,"code":"ok","message":"Source trusted.","data":{"source_id":"existing_unsigned","url":"https://example.invalid/existing/nactopus.json","name":"Existing Unsigned","verified":false,"trusted_unsigned":true,"install_allowed":true,"reapproved":true}}'
send_req '{"id":"tu-1","action":"source_add","url":"owner/existing","preview_token":"ptok_reapprove","trust_unsigned":true}'
wait_for '.busy == false and .last_result != null and .last_result.id == "tu-1"' "unsigned source trust confirmation"
jq -e '.last_result.ok == true and .last_result.code == "ok" and .last_result.data.source_id == "existing_unsigned" and .last_result.data.trusted_unsigned == true and .last_result.data.install_allowed == true and .last_result.data.reapproved == true' "$STATE" >/dev/null
ok "unsigned trust result preserves install_allowed and trusted_unsigned booleans"
assert_contains "$MOCK_LOG" "source-confirm owner/existing ptok_reapprove --trust-unsigned" "trust_unsigned source_add maps to source-confirm --trust-unsigned"
assert_not_contains "$MOCK_LOG" "source-confirm owner/existing ptok_reapprove $FP" "trust_unsigned path omits fingerprint argument"

set_mock_ok source-confirm '{"ok":true,"code":"ok","message":"","data":{"source_id":"added_unsigned","verified":false,"trusted_unsigned":true,"install_allowed":true}}'
send_req '{"id":"tu-2","action":"source_add","url":"owner/unsigned","preview_token":"ptok_unsigned","trust_unsigned":true,"fingerprint":""}'
wait_for '.busy == false and .last_result != null and .last_result.id == "tu-2"' "new unsigned source approval"
jq -e '.last_result.ok == true and .last_result.data.source_id == "added_unsigned"' "$STATE" >/dev/null
assert_contains "$MOCK_LOG" "source-confirm owner/unsigned ptok_unsigned --trust-unsigned" "unsigned preview with empty fingerprint invokes --trust-unsigned"

set_mock_fail source-confirm '{"ok":false,"code":"unsigned","message":"Unsigned approval was rejected.","data":{}}' '' 1
send_req '{"id":"tu-fail","action":"source_add","url":"owner/repo","preview_token":"ptok_fail","trust_unsigned":true}'
wait_for '.busy == false and .last_result != null and .last_result.id == "tu-fail"' "unsigned trust failure propagation"
jq -e '.last_result.ok == false and .last_result.code == "unsigned" and .last_result.message == "Unsigned approval was rejected."' "$STATE" >/dev/null
ok "unsigned trust errors propagate from CLI"

"$JQ" -cn --arg pem "$PEM_A" '{id:"tu-bad6",action:"source_add",url:"owner/repo",preview_token:"ptok_pem_trust",pem:$pem,trust_unsigned:true}' > "$RUN/req"
wait_for '.last_result != null and .last_result.id == "tu-bad6"' "trust_unsigned with pem rejection"
jq -e '.last_result.ok == false and .last_result.code == "invalid_input"' "$STATE" >/dev/null
clear_mock_response source-confirm

echo "=== 2d. Curated source directory fetch ==="
set_mock_ok fetch-directory '{"ok":true,"fetched_at":"2026-12-31T00:00:00Z","sources":[{"id":"official","name":"Nactopus Demo Source","author":"rootedetc","description":"Official showcase","url":"https://raw.githubusercontent.com/rootedetc/nactopus-demo-source/main/index.json","homepage":"https://github.com/rootedetc/nactopus-demo-source","tags":["official","apps","demo"]}]}'
send_req '{"id":"fd-1","action":"fetch_directory"}'
wait_for '.busy == false and .last_result != null and .last_result.id == "fd-1"' "fetch_directory IPC"
jq -e '.last_result.ok == true and .last_result.code == "ok" and .last_result.data.fetched_at == "2026-12-31T00:00:00Z" and (.last_result.data.sources | type) == "array" and (.last_result.data.sources | length) == 1 and .last_result.data.sources[0].id == "official" and .last_result.data.sources[0].url == "https://raw.githubusercontent.com/rootedetc/nactopus-demo-source/main/index.json"' "$STATE" >/dev/null
ok "fetch_directory returns normalized sources in last_result"
assert_contains "$MOCK_LOG" "fetch-directory" "fetch_directory maps to fetch-directory CLI"

set_mock_fail fetch-directory '' 'Failed to fetch source directory.' 1
send_req '{"id":"fd-2","action":"fetch_directory"}'
wait_for '.busy == false and .last_result != null and .last_result.id == "fd-2"' "fetch_directory failure"
jq -e '.last_result.ok == false and .last_result.message == "Failed to fetch source directory."' "$STATE" >/dev/null
ok "fetch_directory failure propagates"
clear_mock_response fetch-directory

echo "=== 2e. Prompt last_ack_id publication for plan/enable ==="
: > "$MOCK_DIR/slow_snapshot"
set_mock_ok plan '{"plan_token":"fast_ack_1","steps":[],"requires_reboot":false,"warnings":[]}'
send_req '{"id":"ack-plan","action":"plan","operation":"install","pkg":"hello"}'
_i=0
while [ "$_i" -lt 50 ]; do
    if [ -f "$STATE" ] && jq -e '.last_ack_id == "ack-plan"' "$STATE" >/dev/null 2>&1; then break; fi
    sleep 0.2 2>/dev/null || sleep 1
    _i=$((_i + 1))
done
jq -e '.last_ack_id == "ack-plan"' "$STATE" >/dev/null || fail_test "plan request was not acknowledged promptly"
# The slow snapshot must still be outstanding when the ack is observed;
# otherwise this would only prove acknowledgement after job completion.
jq -e '.last_result == null or .last_result.id != "ack-plan"' "$STATE" >/dev/null || fail_test "plan ack was not published before slow snapshot completed"
ok "plan request last_ack_id published before slow snapshot completes"
wait_for '.busy == false and .last_result != null and .last_result.id == "ack-plan"' "plan after slow snapshot" 100
rm -f "$MOCK_DIR/slow_snapshot"
clear_mock_response plan

echo "=== 3. Planning and applying opaque tokens ==="
_plan_calls=$(grep -c '^plan ' "$MOCK_LOG" || :)
send_req '{"id":"pl-bad1","action":"plan","operation":"bogus","pkg":"hello"}'
wait_for '.last_result != null and .last_result.id == "pl-bad1"' "plan invalid operation"
jq -e '.last_result.ok == false and .last_result.code == "invalid_input"' "$STATE" >/dev/null
send_req '{"id":"pl-bad2","action":"plan","operation":"install"}'
wait_for '.last_result != null and .last_result.id == "pl-bad2"' "plan missing package"
jq -e '.last_result.ok == false and .last_result.code == "invalid_input"' "$STATE" >/dev/null
send_req '{"id":"pl-bad3","action":"plan","operation":"update_all","pkg":"hello"}'
wait_for '.last_result != null and .last_result.id == "pl-bad3"' "plan update_all rejects pkg"
jq -e '.last_result.ok == false and .last_result.code == "invalid_input"' "$STATE" >/dev/null
send_req '{"id":"pl-bad4","action":"plan","operation":"install","pkg":"hello","steps":[{"action":"install","pkg":"hello"}]}'
wait_for '.last_result != null and .last_result.id == "pl-bad4"' "plan rejects client steps"
jq -e '.last_result.ok == false and .last_result.code == "invalid_input"' "$STATE" >/dev/null
send_req '{"id":"pl-bad5","action":"plan","operation":"install","pkg":"hello","path":"/tmp/x"}'
wait_for '.last_result != null and .last_result.id == "pl-bad5"' "plan rejects client path"
jq -e '.last_result.ok == false and .last_result.code == "invalid_input"' "$STATE" >/dev/null
assert_eq "$(grep -c '^plan ' "$MOCK_LOG")" "$_plan_calls" "invalid plan requests never reach CLI"

set_mock_ok plan "{\"plan_token\":\"plan_1\",\"steps\":[{\"action\":\"install\",\"pkg\":\"hello\",\"source_id\":\"demo\",\"from_version\":null,\"to_version\":\"1.0.0\",\"reason\":\"Requested install\"}],\"requires_reboot\":false,\"warnings\":[\"fixture warning\"]}"
send_req '{"id":"pl-1","action":"plan","operation":"install","pkg":"hello","source_id":"demo"}'
wait_for '.busy == false and .last_result != null and .last_result.id == "pl-1"' "plan install"
jq -e '.last_result.ok == true and .last_result.code == "ok" and .last_result.data.plan_token == "plan_1" and .last_result.data.requires_reboot == false and .last_result.data.warnings == ["fixture warning"] and (.last_result.data.steps | length) == 1 and .last_result.data.steps[0].action == "install" and .last_result.data.steps[0].pkg == "hello" and .last_result.data.steps[0].source_id == "demo" and .last_result.data.steps[0].from_version == null and .last_result.data.steps[0].to_version == "1.0.0"' "$STATE" >/dev/null
ok "plan result matches transaction contract"
assert_contains "$MOCK_LOG" "plan install hello demo" "plan maps to CLI with pkg and source"

set_mock_ok plan '{"plan_token":"plan_ua","steps":[{"action":"update","pkg":"a","source_id":"official","from_version":"1.0.0","to_version":"1.1.0","reason":"Update"},{"action":"update","pkg":"b","source_id":"official","from_version":"2.0.0","to_version":"2.1.0","reason":"Update"}],"requires_reboot":true,"warnings":[]}'
send_req '{"id":"pl-ua","action":"plan","operation":"update_all"}'
wait_for '.busy == false and .last_result != null and .last_result.id == "pl-ua"' "plan update_all"
jq -e '.last_result.ok == true and (.last_result.data.steps | length) == 2 and .last_result.data.requires_reboot == true' "$STATE" >/dev/null
assert_contains "$MOCK_LOG" "plan update_all" "plan update_all omits pkg and source"

set_mock_ok apply-plan '{"ok":true,"code":"ok","message":"Applied.","data":{"applied":["hello"]}}'
send_req '{"id":"ap-1","action":"apply_plan","plan_token":"plan_1"}'
wait_for '.busy == false and .last_result != null and .last_result.id == "ap-1"' "apply_plan success"
jq -e '.last_result.ok == true and .last_result.code == "ok" and .last_result.message == "Applied." and .last_result.data.applied == ["hello"]' "$STATE" >/dev/null
assert_contains "$MOCK_LOG" "apply-plan plan_1" "apply_plan maps to apply-plan CLI"

set_mock_fail apply-plan '{"ok":false,"code":"stale_plan","message":"Plan is stale.","data":{"fingerprint":"drifted"}}' '' 1
send_req '{"id":"ap-2","action":"apply_plan","plan_token":"old_plan"}'
wait_for '.busy == false and .last_result != null and .last_result.id == "ap-2"' "apply_plan stale_plan"
jq -e '.last_result.ok == false and .last_result.code == "stale_plan" and .last_result.message == "Plan is stale." and .last_result.data.fingerprint == "drifted"' "$STATE" >/dev/null
assert_eq "$(jq -r '.last_request.error' "$STATE")" "Plan is stale." "stale_plan populates last_request error"

_apply_calls=$(grep -c '^apply-plan ' "$MOCK_LOG" || :)
send_req '{"id":"ap-bad","action":"apply_plan","plan_token":""}'
wait_for '.last_result != null and .last_result.id == "ap-bad"' "apply_plan token validation"
jq -e '.last_result.ok == false and .last_result.code == "invalid_input"' "$STATE" >/dev/null
assert_eq "$(grep -c '^apply-plan ' "$MOCK_LOG")" "$_apply_calls" "invalid apply_plan does not call CLI"
send_req '{"id":"ap-bad2","action":"apply_plan","plan_token":"plan_1","steps":[]}'
wait_for '.last_result != null and .last_result.id == "ap-bad2"' "apply_plan rejects client steps"
jq -e '.last_result.ok == false and .last_result.code == "invalid_input"' "$STATE" >/dev/null
clear_mock_response plan
clear_mock_response apply-plan

echo "=== 4. Gated existing mutations ==="
: > "$MOCK_DIR/applied.tokens"
set_mock_ok plan '{"plan_token":"gtok_1","steps":[{"action":"install","pkg":"demo","source_id":"demo","from_version":null,"to_version":"1.0.0","reason":"Requested install"}],"requires_reboot":false,"warnings":[]}'
set_mock_ok apply-plan '{"ok":true,"code":"ok","message":"","data":{"applied":["demo"]}}'
send_req '{"id":"g-1","action":"install","package":"demo","source_id":"demo"}'
wait_for '.busy == false and .last_result != null and .last_result.id == "g-1"' "gated install success"
jq -e '.last_result.ok == true and .last_result.code == "ok" and .last_result.data.applied == ["demo"]' "$STATE" >/dev/null
assert_contains "$MOCK_DIR/applied.tokens" "gtok_1" "gated single mutation applies planner token"
assert_contains "$MOCK_LOG" "plan install demo demo" "gated mutation plans requested operation"
assert_contains "$MOCK_LOG" "apply-plan gtok_1" "gated mutation uses apply-plan"

set_mock_ok plan '{"plan_token":"gtok_2","steps":[{"action":"install","pkg":"base","source_id":"demo","from_version":null,"to_version":"1.0.0","reason":"Dependency"},{"action":"install","pkg":"demo","source_id":"demo","from_version":null,"to_version":"1.0.0","reason":"Requested install"}],"requires_reboot":true,"warnings":[]}'
set_mock_ok apply-plan '{"ok":true,"code":"ok","message":"","data":{}}'
: > "$MOCK_DIR/applied.tokens"
send_req '{"id":"g-2","action":"install","package":"demo","source_id":"demo"}'
wait_for '.last_result != null and .last_result.id == "g-2" and .busy == false' "gated install confirmation_required"
jq -e '.last_result.ok == false and .last_result.code == "confirmation_required" and (.last_result.data.steps | length) == 2 and .last_result.data.requires_reboot == true' "$STATE" >/dev/null
assert_eq "$(jq -r '.last_request.ok' "$STATE")" "false" "confirmation_required updates last_request"
[ ! -s "$MOCK_DIR/applied.tokens" ] || fail_test "unapproved plan token was applied"
ok "additional steps refuse mutation without applying token"

set_mock_ok plan '{"plan_token":"gtok_3","steps":[{"action":"enable","pkg":"other","source_id":"official","from_version":null,"to_version":null,"reason":"Prerequisite"}],"requires_reboot":false,"warnings":[]}'
: > "$MOCK_DIR/applied.tokens"
send_req '{"id":"g-3","action":"enable","package":"demo"}'
wait_for '.busy == false and .last_result != null and .last_result.id == "g-3"' "mismatched plan refusal"
jq -e '.last_result.ok == false and .last_result.code == "confirmation_required"' "$STATE" >/dev/null
[ ! -s "$MOCK_DIR/applied.tokens" ] || fail_test "mismatched plan token was applied"
ok "single-step mismatch is refused as confirmation_required"

set_mock_fail plan '{"ok":false,"code":"invalid_input","message":"Incompatible firmware.","data":{"pkg":"bad"}}' '' 1
: > "$MOCK_DIR/applied.tokens"
send_req '{"id":"g-4","action":"enable","package":"bad"}'
wait_for '.busy == false and .last_result != null and .last_result.id == "g-4"' "plan failure propagation"
jq -e '.last_result.ok == false and .last_result.code == "invalid_input" and .last_result.message == "Incompatible firmware." and .last_result.data.pkg == "bad"' "$STATE" >/dev/null
[ ! -s "$MOCK_DIR/applied.tokens" ] || fail_test "failed plan token was applied"
ok "planner failure propagates code, message and data"

# Legacy CLI fallback when the package engine predates the planner.
set_mock_ok legacy '{"ok":true,"command":"install","id":"legacy_pkg"}'
: > "$MOCK_DIR/plan_unknown"
send_req '{"id":"g-5","action":"install","package":"legacy_pkg"}'
wait_for '.busy == false and .last_result != null and .last_result.id == "g-5"' "legacy planner fallback"
jq -e '.last_result.ok == true' "$STATE" >/dev/null
assert_contains "$MOCK_LOG" "install legacy_pkg" "missing planner falls back to legacy CLI"
rm -f "$MOCK_DIR/plan_unknown"
clear_mock_response legacy
clear_mock_response plan
clear_mock_response apply-plan

echo "=== 5. Busy handling, queue gating and update_all ==="
: > "$MOCK_DIR/slow_sync"
set_mock_ok sync '{"ok":true}'
send_req '{"id":"busy-sync","action":"sync"}'
wait_for '.busy == true and .last_request.id == "busy-sync"' "slow sync busy"
send_req '{"id":"busy-preview","action":"source_preview","url":"owner/repo"}'
wait_for '.last_result != null and .last_result.id == "busy-preview"' "busy preview rejection"
jq -e '.last_result.ok == false and .last_result.code == "busy" and .last_result.message == "Another operation is in progress."' "$STATE" >/dev/null
send_req '{"id":"busy-plan","action":"plan","operation":"install","pkg":"hello"}'
wait_for '.last_result != null and .last_result.id == "busy-plan"' "busy plan rejection"
jq -e '.last_result.ok == false and .last_result.code == "busy"' "$STATE" >/dev/null
wait_for '.busy == false and .last_result != null and .last_result.id == "busy-sync"' "slow sync completion" 150
rm -f "$MOCK_DIR/slow_sync"
clear_mock_response sync

: > "$MOCK_DIR/applied.tokens"
set_mock_ok plan '{"plan_token":"qplan_1","steps":[{"action":"install","pkg":"qpkg","source_id":"official","from_version":null,"to_version":"1.0.0","reason":"Requested install"}],"requires_reboot":false,"warnings":[]}'
set_mock_ok apply-plan '{"ok":true,"code":"ok","message":"","data":{"applied":["qpkg"]}}'
send_req '{"id":"eq-1","action":"enqueue","job_action":"install","package":"qpkg","source_id":"official"}'
# The acceptance response is published before the queued gate worker starts, so
# wait for the drained queue and the worker's apply-plan result rather than the
# accepted eq-1 state (which also has busy=false and ok=true).
wait_for '.busy == false and (.queue | length) == 0 and .last_result != null and .last_result.id == "eq-1" and .last_result.ok == true and .last_result.code == "ok" and .last_result.data.applied == ["qpkg"]' "gated enqueue success"
jq -e '.last_result.ok == true and .last_result.code == "ok"' "$STATE" >/dev/null
assert_contains "$MOCK_DIR/applied.tokens" "qplan_1" "accepted enqueue executes planner token"
assert_contains "$MOCK_LOG" "plan install qpkg official" "enqueue plans requested job"
assert_contains "$MOCK_LOG" "apply-plan qplan_1" "queued job applies approved token"

set_mock_ok plan '{"plan_token":"qplan_2","steps":[{"action":"install","pkg":"dep","source_id":"official","from_version":null,"to_version":"1.0.0","reason":"Dependency"},{"action":"install","pkg":"qpkg2","source_id":"official","from_version":null,"to_version":"1.0.0","reason":"Requested install"}],"requires_reboot":false,"warnings":[]}'
: > "$MOCK_DIR/applied.tokens"
send_req '{"id":"eq-2","action":"enqueue","job_action":"install","package":"qpkg2","source_id":"official"}'
wait_for '.last_result != null and .last_result.id == "eq-2"' "enqueue confirmation_required"
jq -e '.last_result.ok == false and .last_result.code == "confirmation_required" and (.last_result.data.steps | length) == 2' "$STATE" >/dev/null
jq -e '(.queue | length) == 0' "$STATE" >/dev/null
[ ! -s "$MOCK_DIR/applied.tokens" ] || fail_test "unapproved enqueue applied token"
ok "enqueue refuses additional changes before queueing"

set_mock_ok plan '{"plan_token":"uaplan_1","steps":[{"action":"update","pkg":"a","source_id":"official","from_version":"1.0.0","to_version":"1.1.0","reason":"Update"},{"action":"update","pkg":"b","source_id":"official","from_version":"1.0.0","to_version":"1.1.0","reason":"Update"}],"requires_reboot":true,"warnings":[]}'
set_mock_ok apply-plan '{"ok":true,"code":"ok","message":"","data":{"applied":["a","b"]}}'
: > "$MOCK_DIR/applied.tokens"
send_req '{"id":"ua-1","action":"update_all","include_self":false}'
wait_for '.busy == false and .last_result != null and .last_result.id == "ua-1"' "gated update_all"
jq -e '.last_result.ok == true and .last_result.code == "ok" and .last_result.data.applied == ["a","b"] and .update_prompt.dismissed == true' "$STATE" >/dev/null
assert_contains "$MOCK_LOG" "plan update_all" "update_all uses planner"
assert_contains "$MOCK_DIR/applied.tokens" "uaplan_1" "update_all applies one approved graph"

_plan_ua=$(grep -c '^plan update_all' "$MOCK_LOG" || :)
send_req '{"id":"ua-bad","action":"update_all","include_self":"yes"}'
wait_for '.last_result != null and .last_result.id == "ua-bad"' "update_all invalid include_self"
jq -e '.last_result.ok == false and .last_result.code == "invalid_input"' "$STATE" >/dev/null
assert_eq "$(grep -c '^plan update_all' "$MOCK_LOG")" "$_plan_ua" "invalid update_all does not call planner"
clear_mock_response plan
clear_mock_response apply-plan

echo "=== 5b. Settings reset approval tokens ==="
mkdir -p "$ROOT/packages/demo" "$ROOT/config"
cat > "$ROOT/packages/demo/manifest.json" <<'JSON'
{"id":"demo","name":"Demo","version":"1.0.0","category":"utility","settings_schema":[
 {"key":"enabled_opt","label":"Enable opt","type":"toggle","default":true},
 {"key":"level","label":"Level","type":"slider","min":10,"max":100,"step":5,"default":50},
 {"key":"mode","label":"Mode","type":"select","options":["fast","slow"],"default":"fast"}
]}
JSON
printf '{"enabled_opt":true,"level":53,"mode":"fast","old_key":"stale"}\n' > "$ROOT/config/demo.json"
VALID_VALUES='{"enabled_opt":true,"level":50,"mode":"slow"}'

send_req "{\"id\":\"cfg-challenge\",\"action\":\"set_config\",\"package\":\"demo\",\"values\":$VALID_VALUES}"
wait_for '.busy == false and .last_result != null and .last_result.id == "cfg-challenge"' "settings confirmation challenge"
jq -e '.last_result.ok == false and .last_result.code == "confirmation_required" and (.last_result.data.removed | index("old_key") != null) and (.last_result.data.incompatible | index("level") != null) and ((.last_result.data.confirmation_token | type) == "string") and (.last_result.data.confirmation_token | length) >= 16' "$STATE" >/dev/null
ok "settings reset returns confirmation_required with removed/incompatible keys and token"
jq -e '.old_key == "stale" and .level == 53' "$ROOT/config/demo.json" >/dev/null
ok "settings challenge does not mutate config"
CFG_TOKEN=$(jq -r '.last_result.data.confirmation_token' "$STATE")

send_req "{\"id\":\"cfg-badtok\",\"action\":\"set_config\",\"package\":\"demo\",\"values\":$VALID_VALUES,\"approve_reset\":true,\"confirmation_token\":\"deadbeefdeadbeefdeadbeefdeadbeef\"}"
wait_for '.busy == false and .last_result != null and .last_result.id == "cfg-badtok"' "wrong settings token"
jq -e '.last_result.ok == false and .last_result.code == "invalid_token"' "$STATE" >/dev/null
jq -e '.old_key == "stale" and .level == 53' "$ROOT/config/demo.json" >/dev/null
ok "wrong settings confirmation token rejected without mutation"

send_req "{\"id\":\"cfg-notok\",\"action\":\"set_config\",\"package\":\"demo\",\"values\":$VALID_VALUES,\"approve_reset\":true}"
wait_for '.busy == false and .last_result != null and .last_result.id == "cfg-notok"' "settings token required after challenge"
jq -e '.last_result.ok == false and .last_result.code == "confirmation_required" and .last_result.data.confirmation_token == "'"$CFG_TOKEN"'"' "$STATE" >/dev/null
ok "matching live challenge token is required once issued"

send_req "{\"id\":\"cfg-approve\",\"action\":\"set_config\",\"package\":\"demo\",\"values\":$VALID_VALUES,\"approve_reset\":true,\"confirmation_token\":\"$CFG_TOKEN\"}"
wait_for '.busy == false and .last_result != null and .last_result.id == "cfg-approve"' "approved settings reset"
jq -e '.last_result.ok == true and .last_result.code == "ok"' "$STATE" >/dev/null
jq -e '.enabled_opt == true and .level == 50 and .mode == "slow" and (has("old_key") | not)' "$ROOT/config/demo.json" >/dev/null
ok "approved settings reset removes incompatible and removed keys"

send_req "{\"id\":\"cfg-reuse\",\"action\":\"set_config\",\"package\":\"demo\",\"values\":$VALID_VALUES,\"approve_reset\":true,\"confirmation_token\":\"$CFG_TOKEN\"}"
wait_for '.busy == false and .last_result != null and .last_result.id == "cfg-reuse"' "reused settings token"
jq -e '.last_result.ok == false and .last_result.code == "invalid_token"' "$STATE" >/dev/null
ok "settings confirmation token is single-use"

send_req '{"id":"cfg-normal","action":"set_config","package":"demo","values":{"level":60}}'
wait_for '.busy == false and .last_result != null and .last_result.id == "cfg-normal"' "normal settings update"
jq -e '.last_result.ok == true and .last_result.code == "ok"' "$STATE" >/dev/null
jq -e '.level == 60 and .mode == "slow"' "$ROOT/config/demo.json" >/dev/null
ok "non-invalid settings update merges values"

printf '{"enabled_opt":true,"level":53,"mode":"fast","old_key":"stale"}\n' > "$ROOT/config/demo.json"
send_req "{\"id\":\"cfg-direct-approve\",\"action\":\"set_config\",\"package\":\"demo\",\"values\":$VALID_VALUES,\"approve_reset\":true}"
wait_for '.busy == false and .last_result != null and .last_result.id == "cfg-direct-approve"' "direct approve_reset"
jq -e '.last_result.ok == true and .last_result.code == "ok"' "$STATE" >/dev/null
jq -e '.level == 50 and .mode == "slow" and (has("old_key") | not)' "$ROOT/config/demo.json" >/dev/null
ok "explicit approve_reset without prior challenge resets settings"

printf '{"enabled_opt":true,"level":53,"mode":"fast","old_key":"stale"}\n' > "$ROOT/config/demo.json"
_cfg_before=$(cat "$ROOT/config/demo.json")
send_req "{\"id\":\"cfg-unknown\",\"action\":\"set_config\",\"package\":\"demo\",\"values\":{\"level\":50,\"bogus\":true},\"approve_reset\":true}"
wait_for '.busy == false and .last_result != null and .last_result.id == "cfg-unknown"' "unknown setting key"
jq -e '.last_result.ok == false and .last_result.code == "invalid_input" and (.last_result.message | test("Unknown setting key"))' "$STATE" >/dev/null
send_req "{\"id\":\"cfg-badval\",\"action\":\"set_config\",\"package\":\"demo\",\"values\":{\"level\":53},\"approve_reset\":true}"
wait_for '.busy == false and .last_result != null and .last_result.id == "cfg-badval"' "invalid setting value"
jq -e '.last_result.ok == false and .last_result.code == "invalid_input" and (.last_result.message | test("Invalid value"))' "$STATE" >/dev/null
assert_eq "$(cat "$ROOT/config/demo.json")" "$_cfg_before" "invalid settings submissions do not mutate config"

send_req "{\"id\":\"cfg-rollback\",\"action\":\"set_config\",\"package\":\"demo\",\"values\":$VALID_VALUES}"
wait_for '.busy == false and .last_result != null and .last_result.id == "cfg-rollback"' "rollback challenge"
ROLLBACK_TOKEN=$(jq -r '.last_result.data.confirmation_token' "$STATE")
: > "$MOCK_DIR/set-config-fail"
send_req "{\"id\":\"cfg-rollback-fail\",\"action\":\"set_config\",\"package\":\"demo\",\"values\":$VALID_VALUES,\"approve_reset\":true,\"confirmation_token\":\"$ROLLBACK_TOKEN\"}"
wait_for '.busy == false and .last_result != null and .last_result.id == "cfg-rollback-fail"' "failed settings reset rollback"
jq -e '.last_result.ok == false' "$STATE" >/dev/null
rm -f "$MOCK_DIR/set-config-fail"
assert_eq "$(cat "$ROOT/config/demo.json")" "$_cfg_before" "failed reset restores original config"
jq -e '(.old_key == "stale") and (.level == 53)' "$ROOT/config/demo.json" >/dev/null
ok "failed reset rollback preserves incompatible settings"

send_req "{\"id\":\"cfg-badflag\",\"action\":\"set_config\",\"package\":\"demo\",\"values\":$VALID_VALUES,\"approve_reset\":\"yes\"}"
wait_for '.last_result != null and .last_result.id == "cfg-badflag"' "invalid approve_reset type"
jq -e '.last_result.ok == false and .last_result.code == "invalid_input"' "$STATE" >/dev/null
send_req "{\"id\":\"cfg-tok-noapprove\",\"action\":\"set_config\",\"package\":\"demo\",\"values\":$VALID_VALUES,\"confirmation_token\":\"abcdefabcdefabcdefabcdefabcdef\"}"
wait_for '.last_result != null and .last_result.id == "cfg-tok-noapprove"' "token without approve_reset"
jq -e '.last_result.ok == false and .last_result.code == "invalid_input"' "$STATE" >/dev/null
send_req '{"id":"cfg-wrong-action","action":"status","package":"","approve_reset":true}'
wait_for '.last_result != null and .last_result.id == "cfg-wrong-action"' "approve_reset on unsupported action"
jq -e '.last_result.ok == false and .last_result.code == "invalid_input"' "$STATE" >/dev/null
ok "unsupported settings approval inputs fail explicitly"
rm -rf "$ROOT/packages/demo" "$ROOT/config/demo.json"

echo "=== 5c. Update All include_self ordering and no duplicate manager update ==="
jq '.self_update.available = true | .self_update.version = "0.3.0"' "$MOCK_DIR/snapshot.json" > "$MOCK_DIR/snapshot.tmp" &&
    mv -f "$MOCK_DIR/snapshot.tmp" "$MOCK_DIR/snapshot.json"
set_mock_ok plan '{"plan_token":"splan_inc_1","steps":[{"action":"update","pkg":"a","source_id":"official","from_version":"1.0.0","to_version":"1.1.0","reason":"Update"}],"requires_reboot":false,"warnings":[]}'
set_mock_ok apply-plan '{"ok":true,"code":"ok","message":"","data":{"applied":["a"],"requires_reboot":false}}'
_su_before=$(grep -c '^self-update' "$MOCK_LOG" || :)
send_req '{"id":"inc-plan","action":"plan","operation":"update_all","include_self":true}'
wait_for '.busy == false and .last_result != null and .last_result.id == "inc-plan"' "plan update_all include_self"
jq -e '.last_result.ok == true and .last_result.data.plan_token == "splan_inc_1"' "$STATE" >/dev/null
send_req '{"id":"inc-apply","action":"apply_plan","plan_token":"splan_inc_1"}'
wait_for '.busy == false and .last_result != null and .last_result.id == "inc-apply"' "apply_plan include_self"
jq -e '.last_result.ok == true' "$STATE" >/dev/null
sleep 2
jq -e '(.queue | length) == 0 and (.active_job == null)' "$STATE" >/dev/null
assert_eq "$(grep -c '^self-update' "$MOCK_LOG" || :)" "$_su_before" "plan/apply_plan does not auto-queue manager update"
send_req '{"id":"inc-enqueue-self","action":"enqueue","job_action":"self_update","package":"","source_id":""}'
for _t in $(seq 1 30); do
    [ "$(grep -c '^self-update' "$MOCK_LOG" || :)" -gt "$_su_before" ] && break
    sleep 0.2 2>/dev/null || sleep 1
done
wait_for '.busy == false and (.queue | length) == 0' "Store separate self_update completion"
assert_eq "$(grep -c '^self-update' "$MOCK_LOG" || :)" "$((_su_before + 1))" "Store queues exactly one separate manager update"

set_mock_ok plan '{"plan_token":"lplan_ua_inc","steps":[{"action":"update","pkg":"a","source_id":"official","from_version":"1.0.0","to_version":"1.1.0","reason":"Update"}],"requires_reboot":false,"warnings":[]}'
set_mock_ok apply-plan '{"ok":true,"code":"ok","message":"","data":{"applied":["a"],"requires_reboot":false}}'
: > "$MOCK_DIR/applied.tokens"
_su_before=$(grep -c '^self-update' "$MOCK_LOG" || :)
send_req '{"id":"inc-legacy","action":"update_all","include_self":true}'
for _t in $(seq 1 50); do
    [ "$(grep -c '^self-update' "$MOCK_LOG" || :)" -gt "$_su_before" ] && break
    sleep 0.2 2>/dev/null || sleep 1
done
wait_for '.busy == false and (.queue | length) == 0' "legacy update_all completion"
assert_eq "$(grep -c '^self-update' "$MOCK_LOG" || :)" "$((_su_before + 1))" "legacy update_all queues one manager update"
assert_contains "$MOCK_DIR/applied.tokens" "lplan_ua_inc" "legacy update_all applies package graph token"
_apply_line=$(grep -n '^apply-plan lplan_ua_inc$' "$MOCK_LOG" | head -n 1 | cut -d: -f1)
_self_line=$(grep -n '^self-update' "$MOCK_LOG" | tail -n 1 | cut -d: -f1)
if [ -z "$_apply_line" ] || [ -z "$_self_line" ] || [ "$_self_line" -le "$_apply_line" ]; then
    fail_test "manager update did not run after package update graph"
fi
ok "legacy update_all orders package updates before manager update"
sleep 2
assert_eq "$(grep -c '^self-update' "$MOCK_LOG" || :)" "$((_su_before + 1))" "legacy update_all does not duplicate manager update"

set_mock_ok plan '{"plan_token":"lplan_ua_noself","steps":[{"action":"update","pkg":"a","source_id":"official","from_version":"1.0.0","to_version":"1.1.0","reason":"Update"}],"requires_reboot":false,"warnings":[]}'
_su_before=$(grep -c '^self-update' "$MOCK_LOG" || :)
send_req '{"id":"inc-legacy-false","action":"update_all","include_self":false}'
wait_for '.busy == false and .last_result != null and .last_result.id == "inc-legacy-false"' "legacy update_all include_self false"
sleep 2
assert_eq "$(grep -c '^self-update' "$MOCK_LOG" || :)" "$_su_before" "include_self false never queues manager update"

_plan_self_before=$(grep -c '^plan ' "$MOCK_LOG" || :)
send_req '{"id":"inc-bad-plan1","action":"plan","operation":"install","pkg":"hello","include_self":true}'
wait_for '.last_result != null and .last_result.id == "inc-bad-plan1"' "include_self on non-update_all plan"
jq -e '.last_result.ok == false and .last_result.code == "invalid_input"' "$STATE" >/dev/null
send_req '{"id":"inc-bad-plan2","action":"plan","operation":"update_all","include_self":"yes"}'
wait_for '.last_result != null and .last_result.id == "inc-bad-plan2"' "invalid plan include_self type"
jq -e '.last_result.ok == false and .last_result.code == "invalid_input"' "$STATE" >/dev/null
send_req '{"id":"inc-bad-status","action":"status","package":"","include_self":true}'
wait_for '.last_result != null and .last_result.id == "inc-bad-status"' "include_self on unsupported action"
jq -e '.last_result.ok == false and .last_result.code == "invalid_input"' "$STATE" >/dev/null
assert_eq "$(grep -c '^plan ' "$MOCK_LOG" || :)" "$_plan_self_before" "invalid include_self inputs never reach planner"
clear_mock_response plan
clear_mock_response apply-plan

echo "=== 6. Worker supervision ==="
set_mock_ok fetch-media '{"ok":true}'
send_req '{"id":"fm-1","action":"fetch_media","urls":["https://example.invalid/img.png"]}'
wait_for '.last_result != null and .last_result.id == "fm-1"' "media request ack"
jq -e '.last_result.ok == true and .last_result.code == "ok"' "$STATE" >/dev/null
for _t in $(seq 1 30); do
    grep -q '^fetch-media https://example.invalid/img.png' "$MOCK_LOG" && break
    sleep 0.2 2>/dev/null || sleep 1
done
assert_contains "$MOCK_LOG" "fetch-media https://example.invalid/img.png" "media worker maps fetch-media"

echo "=== 6b. Launch release defers without blocking a busy Store worker ==="
DEFER_GEN=dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd
set_mock_ok prepare-launch "{\"ok\":true,\"code\":\"ok\",\"message\":\"\",\"data\":{\"token\":\"lease-defer\",\"package\":\"hello\",\"entrypoint\":\"payload/Main.qml\",\"generation\":\"$DEFER_GEN\",\"payload_sha256\":\"$DEFER_GEN\",\"manifest_sha256\":\"$DEFER_GEN\",\"url\":\"file:///tmp/nactopus/launch/hello-$DEFER_GEN/package/hello/payload/Main.qml\"}}"
printf '%s\n' '{"id":"prepare-lease-defer","action":"prepare_launch","token":"lease-defer","package":"hello"}' > "$RUN/launch-req"
wait_launch_result lease-defer '.ok == true and .data.token == "lease-defer"' "deferred release setup"
set_mock_ok release-launch '{"ok":true,"code":"ok","message":"","data":{}}'
: > "$MOCK_DIR/slow_sync"
send_req '{"id":"launch-defer-sync","action":"sync"}'
wait_for '.busy == true and .last_request.id == "launch-defer-sync"' "Store worker busy before launch release"
printf '%s\n' '{"id":"release-lease-defer-1","action":"release_launch","token":"lease-defer"}' > "$RUN/launch-req"
sleep 1
assert_not_contains "$MOCK_LOG" "release-launch lease-defer" "busy Store worker does not block in launch release"
rm -f "$MOCK_DIR/slow_sync"
wait_for '.busy == false and .last_request.id == "launch-defer-sync"' "Store worker completes before deferred release" 100
_i=0
while [ "$_i" -lt 50 ] && [ -f "$RUN/launch-results/lease-defer.json" ]; do
    sleep 0.2 2>/dev/null || sleep 1
    _i=$((_i + 1))
done
[ ! -f "$RUN/launch-results/lease-defer.json" ] || fail_test "deferred launch release did not retry after worker completion"
assert_contains "$MOCK_LOG" "release-launch lease-defer" "deferred launch release retries when mutation lock is free"
clear_mock_response prepare-launch
clear_mock_response release-launch

: > "$MOCK_DIR/spawn_child"
rm -f "$MOCK_DIR/child.pid"
send_req '{"id":"child-sync","action":"sync"}'
for _t in $(seq 1 50); do
    [ -s "$MOCK_DIR/child.pid" ] && break
    sleep 0.2 2>/dev/null || sleep 1
done
[ -s "$MOCK_DIR/child.pid" ] || fail_test "mock worker did not start child process"
child_pid=$(cat "$MOCK_DIR/child.pid")
kill "$DAEMON_PID" 2>/dev/null || :
wait "$DAEMON_PID" 2>/dev/null || :
DAEMON_PID=""
for _t in $(seq 1 30); do
    kill -0 "$child_pid" 2>/dev/null || break
    sleep 0.2 2>/dev/null || sleep 1
done
if kill -0 "$child_pid" 2>/dev/null; then
    kill -KILL "$child_pid" 2>/dev/null || :
    fail_test "daemon shutdown leaked worker child process"
fi
ok "daemon shutdown terminates worker process tree"
rm -f "$MOCK_DIR/spawn_child"
clear_mock_response fetch-media

printf '\nALL IPC TESTS PASSED (%d assertions)\n' "$PASS"
