#!/bin/sh
# Sources row tests: normalization, onboarding, pins, snapshots, stale cache and
# error classification. Uses only local fixtures and a mock curl; no network.
set -eu

REPO_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
SRC="$REPO_DIR/daemon/sources.sh"
JQ_BIN=$(command -v jq 2>/dev/null || :)

TEST_TMP=$(mktemp -d "${TMPDIR:-/tmp}/nactopus-sources.XXXXXX")
TEST_ROOT="$TEST_TMP/root"
TEST_RUN="$TEST_TMP/run"
FIXTURES="$TEST_TMP/fixtures"
MOCK_STATE="$TEST_TMP/mock-state"
LOG="$TEST_TMP/curl.log"
mkdir -p "$TEST_ROOT/bin" "$TEST_ROOT/etc" "$TEST_RUN" "$FIXTURES" "$MOCK_STATE"

cleanup() {
    rm -rf "$TEST_TMP"
}
trap cleanup EXIT HUP INT TERM

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); printf '[PASS] %s\n' "$1"; }
fail_test() { FAIL=$((FAIL + 1)); printf '[FAIL] %s\n' "$1" >&2; exit 1; }
assert_eq() {
    if [ "$1" != "$2" ]; then fail_test "$3 (expected '$2', got '$1')"; fi
    ok "$3"
}
assert_contains() {
    case "$1" in
        *"$2"*) ;;
        *) fail_test "$3 (missing '$2' in '$1')" ;;
    esac
    ok "$3"
}
assert_fail() {
    _af_desc=$1
    shift
    if "$@" >"$TEST_TMP/assert.out" 2>"$TEST_TMP/assert.err"; then
        fail_test "$_af_desc (expected failure, but succeeded)"
    fi
    ok "$_af_desc"
}

sha256_file() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | cut -d ' ' -f1
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | cut -d ' ' -f1
    else
        openssl dgst -sha256 "$1" | sed 's/^.*= //'
    fi
}

fp_of() {
    _fp_tmp=$(mktemp "${TMPDIR:-/tmp}/nactopus-fp.XXXXXX")
    openssl pkey -pubin -in "$1" -outform DER -out "$_fp_tmp" 2>/dev/null || { rm -f "$_fp_tmp"; return 1; }
    _fp_out=$(sha256_file "$_fp_tmp")
    rm -f "$_fp_tmp"
    printf '%s' "$_fp_out" | tr 'A-F' 'a-f'
}

# Mock curl. Maps https://mock.local/<path> and canonical GitHub URLs to
# fixture files; supports controls for HTTP status, Retry-After, curl exit
# codes and per-request sequence counters.
cat > "$TEST_ROOT/bin/curl" <<'EOF'
#!/bin/sh
_out=""
_hdr=""
_wout=""
_url=""
while [ $# -gt 0 ]; do
    case $1 in
        -o) _out=$2; shift 2 ;;
        -D) _hdr=$2; shift 2 ;;
        -w) _wout=$2; shift 2 ;;
        --max-filesize|--connect-timeout|--max-time|--proto|--proto-redir|--cacert|--max-redirs) shift 2 ;;
        -sSL|-s|-S|-L|-f|-g) shift ;;
        https://*) _url=$1; shift ;;
        *) shift ;;
    esac
done
[ -n "$_url" ] || exit 2
if [ -n "${MOCK_CURL_LOG:-}" ]; then printf '%s\n' "$_url" >> "$MOCK_CURL_LOG"; fi
_rel=""
case $_url in
    https://mock.local/*)
        _rel=${_url#https://mock.local/} ;;
    https://raw.githubusercontent.com/rootedetc/nactopus-demo-source/main/index.json)
        _rel="official_demo.json" ;;
    https://raw.githubusercontent.com/rootedetc/nactopus-demo-source/main/index.json.sig)
        _rel="official_demo.json.sig" ;;
    https://raw.githubusercontent.com/rootedetc/nactopus-demo-source/main/publisher.pub)
        _rel="official_demo_publisher.pub" ;;
    https://github.com/*/releases/latest/download/*)
        _rest=${_url#https://github.com/}
        _owner=${_rest%%/*}; _rest=${_rest#*/}
        _repo=${_rest%%/*}; _rest=${_rest#*/}
        _asset=${_rest##*/}
        _owner=$(printf '%s' "$_owner" | tr 'A-Z' 'a-z')
        _repo=$(printf '%s' "$_repo" | tr 'A-Z' 'a-z')
        _rel="gh_${_owner}_${_repo}_${_asset}" ;;
    *)
        _rel="other" ;;
esac
_counter_dir=${MOCK_STATE_DIR:-/tmp}/counts
mkdir -p "$_counter_dir" 2>/dev/null || :
_safe=$(printf '%s' "$_rel" | tr '/' '_')
_cfile="$_counter_dir/$_safe"
_n=0
[ -f "$_cfile" ] && _n=$(cat "$_cfile" 2>/dev/null || printf '0')
_n=$((_n + 1))
printf '%s\n' "$_n" > "$_cfile"
_fx="${MOCK_FIXTURES:-}/$_rel"
if [ -f "${MOCK_FIXTURES:-}/seq/$_rel.$_n" ]; then
    _fx="${MOCK_FIXTURES:-}/seq/$_rel.$_n"
fi
_ctl="${MOCK_FIXTURES:-}/control/$_rel"
if [ -f "$_ctl.curl_exit" ]; then
    exit "$(cat "$_ctl.curl_exit")"
fi
_status=200
if [ -f "$_ctl.status" ]; then
    _status=$(cat "$_ctl.status")
elif [ ! -f "$_fx" ]; then
    _status=404
fi
if [ -n "$_hdr" ]; then
    printf 'HTTP/1.1 %s X\r\n' "$_status" > "$_hdr"
    if [ -f "$_ctl.retry_after" ]; then
        printf 'Retry-After: %s\r\n' "$(cat "$_ctl.retry_after")" >> "$_hdr"
    fi
    printf '\r\n' >> "$_hdr"
fi
if [ -n "$_wout" ]; then
    printf '%s' "$_status"
fi
if [ "$_status" = 200 ] && [ -f "$_fx" ]; then
    cp "$_fx" "$_out"
fi
exit 0
EOF
chmod +x "$TEST_ROOT/bin/curl"

export MOCK_FIXTURES="$FIXTURES"
export MOCK_STATE_DIR="$MOCK_STATE"
export MOCK_CURL_LOG="$LOG"
export NACTOPUS_ROOT="$TEST_ROOT"
export NACTOPUS_RUN="$TEST_RUN"
export NACTOPUS_INDEX_URL="https://mock.local/index.json"
export NACTOPUS_BOOT_ID="boot-test-1"

run_src() {
    NACTOPUS_ROOT="$TEST_ROOT" NACTOPUS_RUN="$TEST_RUN" \
    NACTOPUS_INDEX_URL="${NACTOPUS_INDEX_URL:-https://mock.local/index.json}" \
    MOCK_FIXTURES="$FIXTURES" MOCK_STATE_DIR="$MOCK_STATE" MOCK_CURL_LOG="$LOG" \
    sh "$SRC" "$@"
}

run_src_approve() {
    NACTOPUS_APPROVE_UNSIGNED=1 \
    NACTOPUS_ROOT="$TEST_ROOT" NACTOPUS_RUN="$TEST_RUN" \
    NACTOPUS_INDEX_URL="${NACTOPUS_INDEX_URL:-https://mock.local/index.json}" \
    MOCK_FIXTURES="$FIXTURES" MOCK_STATE_DIR="$MOCK_STATE" MOCK_CURL_LOG="$LOG" \
    sh "$SRC" "$@"
}

run_src_alt() {
    _alt_root=$1 _alt_run=$2
    shift 2
    NACTOPUS_ROOT="$_alt_root" NACTOPUS_RUN="$_alt_run" NACTOPUS_INDEX_URL="" \
    MOCK_FIXTURES="$FIXTURES" MOCK_STATE_DIR="$MOCK_STATE" MOCK_CURL_LOG="$LOG" \
    NACTOPUS_BOOT_ID="boot-test-1" \
    sh "$SRC" "$@"
}

# Helper to make a valid single-package v1 catalog.
make_catalog() {
    _mc_out=$1 _mc_name=$2 _mc_pkg=${3:-hello}
    mkdir -p "${_mc_out%/*}"
    jq -n --arg name "$_mc_name" --arg pkg "$_mc_pkg" '
        {
          schema_version: 1,
          repo: {name: $name, description: "Fixture repository", maintainer: $name,
                 url: "https://mock.local/demo/nactopus.json"},
          packages: [
            {
              id: $pkg, name: "Hello", author: "Example", description: "Fixture package",
              version: "1.0.0", category: "utility", icon: "payload/icon.png",
              firmware: ["44.07.33.32"], hardware: [], conflicts: [],
              payload_sha256: "0000000000000000000000000000000000000000000000000000000000000000",
              requires_reboot: false, settings_schema: [],
              example: false, url: "https://mock.local/hello-1.0.0.tar.gz",
              sha256: "0000000000000000000000000000000000000000000000000000000000000000"
            }
          ]
        }' > "$_mc_out"
}

# Official catalog fixture for bundled source.
cp "$REPO_DIR/repo/index.json" "$FIXTURES/index.json"
cp "$REPO_DIR/repo/index.json" "$FIXTURES/official_demo.json"
NACTOPUS_URL='https://github.com/rootedetc/Nactopus/releases/latest/download/nactopus-release.json'
# Built-in self-update release manifest fixture (not a package catalog).
jq -n '{schema_version:1,version:"0.2.1",firmware:["44.07.33.32"],
    url:"https://mock.local/nactopus-0.2.1.tar.gz",
    sha256:"0000000000000000000000000000000000000000000000000000000000000000",
    changelog:"Fixture release",requires_reboot:false}' \
    > "$FIXTURES/gh_rootedetc_nactopus_nactopus-release.json"

echo "=== 1. Normalization ==="
norm() {
    NACTOPUS_ROOT="$TEST_ROOT" NACTOPUS_RUN="$TEST_RUN" JQ="$JQ_BIN" sh -c '. "$1"; normalize_source_url "$2"' sh "$SRC" "$1"
}
assert_eq "$(norm owner/repo)" "https://github.com/owner/repo/releases/latest/download/nactopus.json" "owner/repo normalizes to latest catalog"
assert_eq "$(norm https://github.com/owner/repo)" "https://github.com/owner/repo/releases/latest/download/nactopus.json" "bare GitHub URL normalizes"
assert_eq "$(norm https://github.com/owner/repo/)" "https://github.com/owner/repo/releases/latest/download/nactopus.json" "trailing slash GitHub URL normalizes"
assert_eq "$(norm https://github.com/owner/repo.git)" "https://github.com/owner/repo/releases/latest/download/nactopus.json" ".git GitHub URL normalizes"
assert_eq "$(norm owner/repo/)" "https://github.com/owner/repo/releases/latest/download/nactopus.json" "shorthand trailing slash normalizes"
assert_eq "$(norm owner/repo.git)" "https://github.com/owner/repo/releases/latest/download/nactopus.json" "shorthand .git normalizes"
assert_eq "$(norm https://raw.githubusercontent.com/owner/repo/main/index.json)" "https://raw.githubusercontent.com/owner/repo/main/index.json" "raw index JSON URL preserved"
assert_eq "$(norm https://example.com/path/nactopus.json)" "https://example.com/path/nactopus.json" "explicit HTTPS JSON URL preserved"
assert_eq "$(norm https://github.com/owner/repo/releases/download/v1/nactopus.json)" "https://github.com/owner/repo/releases/download/v1/nactopus.json" "explicit GitHub release asset JSON URL preserved"
assert_fail "reject GitHub blob page as catalog" norm "https://github.com/owner/repo/blob/main/index.json"
for bad in 'http://example.com/index.json' 'ftp://example.com/x.json' 'owner' 'owner/repo/extra' 'owner/repo?x=1' 'https://user:pass@github.com/owner/repo' 'https://github.com/owner/repo?x=1' 'https://github.com/owner/repo#frag' 'https://github.com/owner/repo%2Fevil' 'https://github.com/owner/..' 'https://github.com/owner/repo/extra' 'https://github.com/owner/repo.git/extra' 'https://example.com/a/../b.json' 'https://example.com/a%2Fb.json' 'https://example.com/a//b.json'; do
    assert_fail "reject invalid source URL: $bad" norm "$bad"
done
# Legacy normalizer retained for stored shorthand migration.
assert_eq "$(NACTOPUS_ROOT="$TEST_ROOT" NACTOPUS_RUN="$TEST_RUN" JQ="$JQ_BIN" sh -c '. "$1"; normalize_source_url_legacy "$2"' sh "$SRC" https://github.com/Old/Repo)" "https://raw.githubusercontent.com/Old/Repo/main/index.json" "legacy normalizer preserves old stored shorthand behavior"

echo "=== 2. Bundled official source / source_rows schema ==="
rows=$(run_src sources)
printf '%s' "$rows" | jq -e 'length == 2 and any(.[]; .id == "nactopus") and (map(select(.id == "official"))[0]) as $o | $o.id == "official" and $o.official == true and $o.url == "https://mock.local/index.json" and $o.verified == false and $o.browse_only == true and $o.unsigned == true and $o.trusted_unsigned == false and $o.install_allowed == false and $o.key_changed == false and $o.signature_verified == false and $o.stale == false and $o.status == "never" and $o.last_success == null and $o.last_attempt == null and $o.error_code == null and $o.http_status == null' >/dev/null
ok "official source row derives unverified state from actual checks, not static flags"
printf '%s' "$rows" | jq -e --arg nurl "$NACTOPUS_URL" 'any(.[]; .id == "nactopus" and .name == "Nactopus" and .url == $nurl and .official == true and .verified == false and .enabled == true and .removable == false and .kind == "self_update" and .status == "never" and .package_count == 0 and .install_allowed == false and .signature_verified == false and .signature_status == "unsigned")' >/dev/null
ok "seeded Nactopus source row keeps official non-removable self-update role without fabricated trust"
assert_eq "$(jq -r '.sources | length' "$REPO_DIR/etc/sources.json")" "2" "repository default ships exactly two sources"
assert_eq "$(jq -r '.sources[0].id' "$REPO_DIR/etc/sources.json")" "nactopus" "repository default puts official Nactopus self-update source first"
assert_eq "$(jq -r '.sources[] | select(.id == "official") | .url' "$REPO_DIR/etc/sources.json")" "https://raw.githubusercontent.com/rootedetc/nactopus-demo-source/main/index.json" "repository default keeps official raw URL"
assert_eq "$(jq -r '.sources[] | select(.id == "official") | .trusted_unsigned' "$REPO_DIR/etc/sources.json")" "true" "repository default marks the built-in official demo URL trusted unsigned"
assert_eq "$(jq -r '.sources[] | select(.id == "official") | [.name, .official, .enabled, .trusted_unsigned, .removable] | @tsv' "$REPO_DIR/etc/sources.json")" "Nactopus Demo Source	true	true	true	true" "repository default official source is removable official demo"
assert_eq "$(jq -r '.sources[] | select(.id == "nactopus") | [.name, .url, .official, .enabled, .removable, .kind] | @tsv' "$REPO_DIR/etc/sources.json")" "Nactopus	$NACTOPUS_URL	true	true	false	self_update" "repository default Nactopus source is official non-removable self-update"
assert_eq "$(jq -r '.sources[] | select(.id == "nactopus") | has("verified")' "$REPO_DIR/etc/sources.json")" "false" "repository default carries no static verified hint for the Nactopus source"
assert_eq "$(find "$REPO_DIR/etc/keys" -name '*.pub' ! -name 'nactopus.pub' -print 2>/dev/null | wc -l | tr -d ' ')" "0" "no fabricated official key is bundled (only the intentional nactopus.pub manager pin)"
run_src sync >/dev/null
rows=$(run_src sources)
printf '%s' "$rows" | jq -e '(map(select(.id == "official"))[0]) as $o | $o.status == "synced" and $o.verified == false and $o.browse_only == true and $o.trusted_unsigned == false and $o.install_allowed == false and $o.package_count == 3 and ($o.last_success | type == "string" and test("Z$")) and ($o.last_attempt | type == "string" and test("Z$"))' >/dev/null
ok "override official URL is not the built-in demo URL and stays untrusted browse-only"
printf '%s' "$rows" | jq -e --arg nurl "$NACTOPUS_URL" 'any(.[]; .id == "nactopus" and .url == $nurl and .kind == "self_update" and .removable == false and .status == "synced" and .error == "" and .error_code == null and .stale == false and .verified == false and .install_allowed == false and .signature_verified == false and .signature_status == "unsigned" and .fingerprint == null and .package_count == 0 and (.last_success | type == "string" and test("Z$")))' >/dev/null
ok "Nactopus self-update source syncs for display without a pin but stays unverified and not install_allowed"
jq -e '.nactopus.verified == false and .nactopus.fingerprint == null and .nactopus.status == "synced"' "$TEST_RUN/sources-status.json" >/dev/null
ok "no-pin self-update sync records verified=false with no fingerprint"
jq -e '.schema_version == 1 and (.packages | length) == 3 and all(.packages[]; .source_id == "official" and .verified == false and .trusted_unsigned == false and .install_allowed == false and .browse_only == true)' "$TEST_RUN/cache/index.json" >/dev/null
ok "merged catalog includes untrusted unsigned feed with derived verified=false and install_allowed=false"

echo "=== 2b. Built-in exact official demo URL usable unsigned without keys ==="
DEMO_ROOT="$TEST_TMP/demo-root"
DEMO_RUN="$TEST_TMP/demo-run"
mkdir -p "$DEMO_ROOT/bin" "$DEMO_ROOT/etc" "$DEMO_RUN"
cp "$TEST_ROOT/bin/curl" "$DEMO_ROOT/bin/curl"
cp "$REPO_DIR/etc/sources.json" "$DEMO_ROOT/etc/sources.json"
run_src_alt "$DEMO_ROOT" "$DEMO_RUN" sync >/dev/null
assert_eq "$(find "$DEMO_ROOT/etc" -type f -name '*.pub' -print 2>/dev/null | wc -l | tr -d ' ')" "0" "built-in official demo sync needs no keys"
rows=$(run_src_alt "$DEMO_ROOT" "$DEMO_RUN" sources)
printf '%s' "$rows" | jq -e '(map(select(.id == "official"))[0]) as $o | $o.id == "official" and $o.official == true and $o.url == "https://raw.githubusercontent.com/rootedetc/nactopus-demo-source/main/index.json" and $o.status == "synced" and $o.verified == false and $o.unsigned == true and $o.trusted_unsigned == true and $o.install_allowed == true and $o.browse_only == false and $o.stale == false and $o.signature_status == "unsigned" and $o.fingerprint == null' >/dev/null
ok "built-in exact official demo URL is installable unsigned while verified stays cryptographic false"
jq -e '.schema_version == 1 and (.packages | length) == 3 and all(.packages[]; .source_id == "official" and .official == true and .verified == false and .trusted_unsigned == true and .install_allowed == true and .stale == false and .unsigned == true and .signature_status == "unsigned")' "$DEMO_RUN/cache/index.json" >/dev/null
ok "catalog rows emit install_allowed=true and trusted_unsigned=true for built-in unsigned official demo"
if NACTOPUS_ROOT="$DEMO_ROOT" NACTOPUS_RUN="$DEMO_RUN" JQ="$JQ_BIN" sh -c '. "$1"; sources_cache_installable official' sh "$SRC"; then
    ok "built-in unsigned official demo passes source installability check"
else
    fail_test "built-in unsigned official demo should be installable"
fi
# Stale built-in unsigned data must never remain install_allowed.
mkdir -p "$FIXTURES/control"
printf '500\n' > "$FIXTURES/control/official_demo.json.status"
run_src_alt "$DEMO_ROOT" "$DEMO_RUN" sync >/dev/null 2>&1 || :
rm -f "$FIXTURES/control/official_demo.json.status"
rows=$(run_src_alt "$DEMO_ROOT" "$DEMO_RUN" sources)
printf '%s' "$rows" | jq -e '(map(select(.id == "official"))[0]) as $o | $o.status == "stale" and $o.stale == true and $o.error_code == "http" and $o.verified == false and $o.trusted_unsigned == true and $o.install_allowed == false and $o.browse_only == false' >/dev/null
ok "stale built-in unsigned official demo is not install_allowed"
jq -e 'all(.packages[]; .stale == true and .verified == false and .trusted_unsigned == true and .install_allowed == false)' "$DEMO_RUN/cache/index.json" >/dev/null
ok "stale official demo catalog packages are marked install_allowed=false"
if NACTOPUS_ROOT="$DEMO_ROOT" NACTOPUS_RUN="$DEMO_RUN" JQ="$JQ_BIN" sh -c '. "$1"; sources_cache_installable official' sh "$SRC"; then
    fail_test "stale built-in unsigned official demo should not be installable"
fi
ok "stale built-in unsigned official demo excluded from installable sources"
run_src_alt "$DEMO_ROOT" "$DEMO_RUN" sync >/dev/null
# Pinned key on the official demo must require signature verification and never
# downgrade to the built-in unsigned exception.
openssl genrsa -out "$TEST_TMP/demo-key.pem" 2048 2>/dev/null
openssl rsa -in "$TEST_TMP/demo-key.pem" -pubout -out "$TEST_TMP/demo-pub.pem" 2>/dev/null
mkdir -p "$DEMO_ROOT/etc/keys"
cp "$TEST_TMP/demo-pub.pem" "$DEMO_ROOT/etc/keys/official.pub"
run_src_alt "$DEMO_ROOT" "$DEMO_RUN" sync >/dev/null 2>&1 || :
rows=$(run_src_alt "$DEMO_ROOT" "$DEMO_RUN" sources)
printf '%s' "$rows" | jq -e '(.[] | select(.id == "official")) | .stale == true and .status == "stale" and .error_code == "unsigned" and .verified == false and .trusted_unsigned == false and .install_allowed == false and .browse_only == true' >/dev/null
ok "pinned official demo with missing signature cannot downgrade to unsigned trust"
printf 'invalid-signature\n' > "$FIXTURES/official_demo.json.sig"
run_src_alt "$DEMO_ROOT" "$DEMO_RUN" sync >/dev/null 2>&1 || :
rows=$(run_src_alt "$DEMO_ROOT" "$DEMO_RUN" sources)
printf '%s' "$rows" | jq -e '(.[] | select(.id == "official")) | .stale == true and .status == "stale" and .error_code == "bad_signature" and .verified == false and .trusted_unsigned == false and .install_allowed == false and .browse_only == true' >/dev/null
ok "pinned official demo with invalid signature cannot downgrade to unsigned trust"
openssl dgst -sha256 -sign "$TEST_TMP/demo-key.pem" -out "$FIXTURES/official_demo.json.sig" "$FIXTURES/official_demo.json"
run_src_alt "$DEMO_ROOT" "$DEMO_RUN" sync >/dev/null
rows=$(run_src_alt "$DEMO_ROOT" "$DEMO_RUN" sources)
printf '%s' "$rows" | jq -e '(.[] | select(.id == "official")) | .status == "synced" and .stale == false and .verified == true and .trusted_unsigned == false and .install_allowed == true and .signature_status == "verified" and .fingerprint != null' >/dev/null
ok "cryptographically verified pinned official demo sets verified=true and trusted_unsigned=false"
jq -e 'all(.packages[]; .verified == true and .trusted_unsigned == false and .install_allowed == true and .stale == false)' "$DEMO_RUN/cache/index.json" >/dev/null
ok "catalog marks verified signed official packages install_allowed=true without trusted_unsigned"
printf 'invalid-signature\n' > "$FIXTURES/official_demo.json.sig"
run_src_alt "$DEMO_ROOT" "$DEMO_RUN" sync >/dev/null 2>&1 || :
rows=$(run_src_alt "$DEMO_ROOT" "$DEMO_RUN" sources)
printf '%s' "$rows" | jq -e '(.[] | select(.id == "official")) | .stale == true and .status == "stale" and .error_code == "bad_signature" and .trusted_unsigned == false and .install_allowed == false and .browse_only == false' >/dev/null
ok "tampered pinned official signature marks stale cache non-installable"
if NACTOPUS_ROOT="$DEMO_ROOT" NACTOPUS_RUN="$DEMO_RUN" JQ="$JQ_BIN" sh -c '. "$1"; sources_cache_installable official' sh "$SRC"; then
    fail_test "tampered pinned official demo should not be installable"
fi
ok "tampered pinned official demo excluded from installable sources"
rm -f "$FIXTURES/official_demo.json.sig"

echo "=== 2c. Spoofed official records are never auto-trusted ==="
SPOOF_ROOT="$TEST_TMP/spoof-root"
SPOOF_RUN="$TEST_TMP/spoof-run"
mkdir -p "$SPOOF_ROOT/bin" "$SPOOF_ROOT/etc" "$SPOOF_RUN"
cp "$TEST_ROOT/bin/curl" "$SPOOF_ROOT/bin/curl"
cat > "$SPOOF_ROOT/etc/sources.json" <<'EOF'
{"schema_version":1,"sources":[
 {"id":"official","name":"Nactopus Demo Source","url":"https://raw.githubusercontent.com/rootedetc/nactopus-demo-source/main/index.json.evil","official":true,"enabled":true,"trusted_unsigned":true},
 {"id":"lookalike","name":"Nactopus Demo Source","url":"https://raw.githubusercontent.com/rootedetc/nactopus-demo-source/main/index.json","official":false,"enabled":true,"trusted_unsigned":false},
 {"id":"thirdparty","name":"Community","url":"https://mock.local/index.json","official":false,"enabled":true}
]}
EOF
rows=$(run_src_alt "$SPOOF_ROOT" "$SPOOF_RUN" sources)
printf '%s' "$rows" | jq -e 'any(.[]; .id == "nactopus") and all(.[] | select(.id != "nactopus"); .verified == false and .trusted_unsigned == false and .install_allowed == false and .browse_only == true)' >/dev/null
ok "spoofed official identity, exact-URL lookalike, and legacy third party are not auto-trusted"
jq -e '([.sources[] | select(.id == "official")][0].url) != "https://raw.githubusercontent.com/rootedetc/nactopus-demo-source/main/index.json"' "$SPOOF_ROOT/etc/sources.json" >/dev/null
ok "spoofed official URL is not silently rewritten or upgraded"

echo "=== 2d. Spoofed nactopus records and IDs are never trusted ==="
NSPOOF_ROOT="$TEST_TMP/nspoof-root"
NSPOOF_RUN="$TEST_TMP/nspoof-run"
mkdir -p "$NSPOOF_ROOT/bin" "$NSPOOF_ROOT/etc" "$NSPOOF_RUN"
cp "$TEST_ROOT/bin/curl" "$NSPOOF_ROOT/bin/curl"
cat > "$NSPOOF_ROOT/etc/sources.json" <<'EOF'
{"schema_version":1,"sources":[
 {"id":"nactopus","name":"Nactopus","url":"https://mock.local/evil-nactopus.json","official":true,"verified":true,"enabled":true,"removable":false,"kind":"self_update"}
]}
EOF
rows=$(run_src_alt "$NSPOOF_ROOT" "$NSPOOF_RUN" sources)
printf '%s' "$rows" | jq -e 'length == 1 and .[0].id == "nactopus" and .[0].url == "https://mock.local/evil-nactopus.json" and .[0].verified == false and .[0].install_allowed == false and .[0].browse_only == true' >/dev/null
ok "spoofed nactopus record is not trusted or rewritten"
assert_eq "$(NACTOPUS_ROOT="$TEST_ROOT" NACTOPUS_RUN="$TEST_RUN" JQ="$JQ_BIN" sh -c '. "$1"; derive_source_id "$2"' sh "$SRC" "nactopus")" "src_nactopus" "derived source ID cannot spoof nactopus"
assert_fail "spoofed nactopus source cannot be removed-protected bypass" run_src_alt "$NSPOOF_ROOT" "$NSPOOF_RUN" source-remove nactopus

echo "=== 2e. Built-in self-update source derives trust from the pin ==="
SU_ROOT="$TEST_TMP/su-root"
SU_RUN="$TEST_TMP/su-run"
mkdir -p "$SU_ROOT/bin" "$SU_ROOT/etc" "$SU_RUN"
cp "$TEST_ROOT/bin/curl" "$SU_ROOT/bin/curl"
cat > "$SU_ROOT/etc/sources.json" <<EOF
{"schema_version":1,"sources":[
 {"id":"nactopus","name":"Nactopus","url":"$NACTOPUS_URL","official":true,"enabled":true,"removable":false,"kind":"self_update"}
]}
EOF
SU_MANIFEST="$FIXTURES/gh_rootedetc_nactopus_nactopus-release.json"
SU_SIG="$FIXTURES/gh_rootedetc_nactopus_nactopus-release.json.sig"
rm -f "$SU_SIG"
rows=$(run_src_alt "$SU_ROOT" "$SU_RUN" sources)
printf '%s' "$rows" | jq -e '.[0].id == "nactopus" and .[0].official == true and .[0].removable == false and .[0].kind == "self_update" and .[0].status == "never" and .[0].verified == false and .[0].install_allowed == false and .[0].signature_verified == false and .[0].signature_status == "unsigned"' >/dev/null
ok "built-in self-update row is unverified and not install_allowed before any signed sync"
run_src_alt "$SU_ROOT" "$SU_RUN" sync >/dev/null
rows=$(run_src_alt "$SU_ROOT" "$SU_RUN" sources)
printf '%s' "$rows" | jq -e '.[0].status == "synced" and .[0].verified == false and .[0].install_allowed == false and .[0].signature_status == "unsigned" and .[0].fingerprint == null and .[0].error_code == null' >/dev/null
ok "no-pin HTTPS fetch stays synced for display but unverified and not install_allowed"
jq -e '.nactopus.verified == false and .nactopus.fingerprint == null' "$SU_RUN/sources-status.json" >/dev/null
ok "no-pin sync records verified=false and no fingerprint"
openssl genrsa -out "$TEST_TMP/su-key.pem" 2048 2>/dev/null
openssl rsa -in "$TEST_TMP/su-key.pem" -pubout -out "$SU_ROOT/etc/self-update.pub" 2>/dev/null
FP_SU=$(fp_of "$SU_ROOT/etc/self-update.pub")
assert_fail "pinned self-update source refuses a missing signature" run_src_alt "$SU_ROOT" "$SU_RUN" sync
rows=$(run_src_alt "$SU_ROOT" "$SU_RUN" sources)
printf '%s' "$rows" | jq -e '.[0].status == "error" and .[0].error_code == "unsigned" and .[0].verified == false and .[0].install_allowed == false' >/dev/null
ok "pinned self-update source with missing signature is not verified"
printf 'invalid-signature\n' > "$SU_SIG"
assert_fail "pinned self-update source refuses a bad signature" run_src_alt "$SU_ROOT" "$SU_RUN" sync
rows=$(run_src_alt "$SU_ROOT" "$SU_RUN" sources)
printf '%s' "$rows" | jq -e '.[0].status == "error" and .[0].error_code == "bad_signature" and .[0].verified == false and .[0].install_allowed == false and .[0].signature_status == "invalid"' >/dev/null
ok "pinned self-update source with bad signature is invalid and not install_allowed"
openssl dgst -sha256 -sign "$TEST_TMP/su-key.pem" -out "$SU_SIG" "$SU_MANIFEST"
run_src_alt "$SU_ROOT" "$SU_RUN" sync >/dev/null
rows=$(run_src_alt "$SU_ROOT" "$SU_RUN" sources)
printf '%s' "$rows" | jq -e --arg fp "$FP_SU" '.[0].status == "synced" and .[0].verified == true and .[0].install_allowed == true and .[0].signature_verified == true and .[0].signature_status == "verified" and .[0].unsigned == false and .[0].fingerprint == $fp and .[0].key_fingerprint == $fp and .[0].official == true and .[0].removable == false and .[0].kind == "self_update"' >/dev/null
ok "built-in self-update row is verified with the pin fingerprint only after a real valid signature"
jq -e --arg fp "$FP_SU" '.nactopus.verified == true and .nactopus.fingerprint == $fp' "$SU_RUN/sources-status.json" >/dev/null
ok "signed self-update sync records verified=true and the pinned key fingerprint"
printf 'invalid-signature\n' > "$SU_SIG"
assert_fail "previously verified self-update rejects a bad signature" run_src_alt "$SU_ROOT" "$SU_RUN" sync
rows=$(run_src_alt "$SU_ROOT" "$SU_RUN" sources)
printf '%s' "$rows" | jq -e '.[0].error_code == "bad_signature" and .[0].verified == false and .[0].signature_verified == false and .[0].signature_status == "invalid" and .[0].install_allowed == false' >/dev/null
ok "bad signature clears the built-in source verification display"
rm -f "$SU_ROOT/etc/self-update.pub" "$SU_SIG"
run_src_alt "$SU_ROOT" "$SU_RUN" sync >/dev/null
rows=$(run_src_alt "$SU_ROOT" "$SU_RUN" sources)
printf '%s' "$rows" | jq -e '.[0].status == "synced" and .[0].verified == false and .[0].install_allowed == false and .[0].signature_status == "unsigned" and .[0].fingerprint == null' >/dev/null
ok "removing the pin reverts the built-in row to synced but unverified"

echo "=== 3. Signed preview/confirm, pin and snapshot ==="
openssl genrsa -out "$TEST_TMP/key-a.pem" 2048 2>/dev/null
openssl rsa -in "$TEST_TMP/key-a.pem" -pubout -out "$TEST_TMP/pub-a.pem" 2>/dev/null
FP_A=$(fp_of "$TEST_TMP/pub-a.pem")
mkdir -p "$FIXTURES/demo"
make_catalog "$FIXTURES/demo/nactopus.json" "Demo Publisher" hello
cp "$TEST_TMP/pub-a.pem" "$FIXTURES/demo/publisher.pub"
openssl dgst -sha256 -sign "$TEST_TMP/key-a.pem" -out "$FIXTURES/demo/nactopus.json.sig" "$FIXTURES/demo/nactopus.json"

prev=$(run_src source-preview https://mock.local/demo/nactopus.json)
printf '%s' "$prev" | jq -e --arg fp "$FP_A" '.ok == true and .code == "ok" and .data.url == "https://mock.local/demo/nactopus.json" and .data.name == "Demo Publisher" and .data.count == 1 and .data.fingerprint == $fp and .data.verified == true and (.data.preview_token | test("^[0-9a-f]{64}$"))' >/dev/null
ok "signed explicit source preview returns canonical data and fingerprint"
grep -Fx "https://mock.local/demo/publisher.pub" "$LOG" >/dev/null && grep -Fx "https://mock.local/demo/nactopus.json.sig" "$LOG" >/dev/null
ok "explicit URL fetches sibling publisher.pub and appends .sig"
TOKEN=$(printf '%s' "$prev" | jq -r '.data.preview_token')

# Fingerprint mismatch must not mutate sources/keys and consumes token.
before_sources=$(sha256_file "$TEST_ROOT/etc/sources.json")
badfp=$(printf '%064d' 0)
wrong=$(run_src source-confirm https://mock.local/demo/nactopus.json "$TOKEN" "$badfp" || :)
printf '%s' "$wrong" | jq -e '.ok == false and .code == "fingerprint_mismatch"' >/dev/null
ok "wrong explicit approval fingerprint rejected"
assert_eq "$(sha256_file "$TEST_ROOT/etc/sources.json")" "$before_sources" "fingerprint mismatch left sources untouched"
[ ! -e "$TEST_ROOT/etc/keys/https_mock_local_demo_nactopus_json.pub" ] || fail_test "fingerprint mismatch pinned a key"
ok "fingerprint mismatch left keys untouched"
again=$(run_src source-confirm https://mock.local/demo/nactopus.json "$TOKEN" "$FP_A" || :)
printf '%s' "$again" | jq -e '.ok == false and .code == "invalid_token"' >/dev/null
ok "preview tokens are single-use after mismatch"

# Fresh preview and confirm.
prev=$(run_src source-preview https://mock.local/demo/nactopus.json)
TOKEN=$(printf '%s' "$prev" | jq -r '.data.preview_token')
conf=$(run_src source-confirm https://mock.local/demo/nactopus.json "$TOKEN" "$FP_A")
printf '%s' "$conf" | jq -e --arg fp "$FP_A" '.ok == true and .code == "ok" and .data.source_id == "https_mock_local_demo_nactopus_json" and .data.url == "https://mock.local/demo/nactopus.json" and .data.name == "Demo Publisher" and .data.verified == true and .data.fingerprint == $fp' >/dev/null
ok "source-confirm adds source with approved fingerprint"
[ -f "$TEST_ROOT/etc/keys/https_mock_local_demo_nactopus_json.pub" ] || fail_test "source confirm did not pin publisher key"
assert_eq "$(fp_of "$TEST_ROOT/etc/keys/https_mock_local_demo_nactopus_json.pub")" "$FP_A" "pin file contains verified publisher key"
[ -f "$TEST_RUN/cache/sources/https_mock_local_demo_nactopus_json.json" ] || fail_test "source confirm did not populate cache"
ok "source confirm atomically populates RAM cache"
used=$(run_src source-confirm https://mock.local/demo/nactopus.json "$TOKEN" "$FP_A" || :)
printf '%s' "$used" | jq -e '.ok == false and .code == "invalid_token"' >/dev/null
ok "confirmed preview token cannot be reused"
rows=$(run_src sources)
printf '%s' "$rows" | jq -e 'any(.[]; .name == "Demo Publisher" and .verified == true and .browse_only == false and .unsigned == false and .trusted_unsigned == false and .install_allowed == true and .key_changed == false and .signature_verified == true and .signature_status == "verified" and .fingerprint != null and .key_fingerprint == .fingerprint and .stale == false and .error_code == null and .package_count == 1)' >/dev/null
ok "signed source row shows verified fingerprint and package count"
jq -e 'any(.packages[]; .id == "hello" and .source_name == "Demo Publisher" and .verified == true and .trusted_unsigned == false and .install_allowed == true)' "$TEST_RUN/cache/index.json" >/dev/null
ok "signed source packages are included in merged catalog"

echo "=== 4. Browser-only unsigned legacy and explicit URL preservation ==="
mkdir -p "$FIXTURES/legacy"
make_catalog "$FIXTURES/legacy/index.json" "Legacy Feed" legacy_pkg
prev=$(run_src source-preview https://mock.local/legacy/index.json)
printf '%s' "$prev" | jq -e '.ok == true and .data.verified == false and .data.fingerprint == null and .data.name == "Legacy Feed" and .data.count == 1' >/dev/null
ok "unsigned legacy feed preview is browse-only"
TOKEN=$(printf '%s' "$prev" | jq -r '.data.preview_token')
conf=$(run_src source-confirm https://mock.local/legacy/index.json "$TOKEN" "")
printf '%s' "$conf" | jq -e '.ok == true and .data.verified == false and .data.fingerprint == null and .data.trusted_unsigned == false and .data.install_allowed == false' >/dev/null
ok "unsigned legacy feed confirm requires no fingerprint but is not auto-trusted"
SID_LEGACY=$(printf '%s' "$conf" | jq -r '.data.source_id')
[ ! -e "$TEST_ROOT/etc/keys/$SID_LEGACY.pub" ] || fail_test "unsigned feed created a key pin"
ok "unsigned feed does not create a key pin"
jq -e --arg id "$SID_LEGACY" '([.sources[] | select(.id == $id)][0].trusted_unsigned // false) == false' "$TEST_ROOT/etc/sources.json" >/dev/null
ok "legacy unsigned confirm does not persist trusted_unsigned"
run_src sync >/dev/null
rows=$(run_src sources)
printf '%s' "$rows" | jq -e --arg id "$SID_LEGACY" 'any(.[]; .id == $id and .verified == false and .trusted_unsigned == false and .install_allowed == false and .browse_only == true and .signature_status == "unsigned" and .status == "synced")' >/dev/null
ok "unsigned feed row remains browse-only after sync"
jq -e --arg id "$SID_LEGACY" 'any(.packages[]; .source_id == $id and .verified == false and .trusted_unsigned == false and .install_allowed == false and .browse_only == true)' "$TEST_RUN/cache/index.json" >/dev/null
ok "untrusted unsigned catalog packages emit install_allowed=false and trusted_unsigned=false"
if NACTOPUS_ROOT="$TEST_ROOT" NACTOPUS_RUN="$TEST_RUN" JQ="$JQ_BIN" sh -c '. "$1"; sources_cache_installable "$2"' sh "$SRC" "$SID_LEGACY"; then
    fail_test "untrusted unsigned legacy feed should not be installable"
fi
ok "untrusted unsigned legacy feed excluded from install/update candidate selection"

echo "=== 5. Token binding and expiry ==="
openssl genrsa -out "$TEST_TMP/key-b.pem" 2048 2>/dev/null
openssl rsa -in "$TEST_TMP/key-b.pem" -pubout -out "$TEST_TMP/pub-b.pem" 2>/dev/null
FP_B=$(fp_of "$TEST_TMP/pub-b.pem")
mkdir -p "$FIXTURES/bind"
make_catalog "$FIXTURES/bind/nactopus.json" "Bind Repo" bind_pkg
cp "$TEST_TMP/pub-b.pem" "$FIXTURES/bind/publisher.pub"
openssl dgst -sha256 -sign "$TEST_TMP/key-b.pem" -out "$FIXTURES/bind/nactopus.json.sig" "$FIXTURES/bind/nactopus.json"
prev=$(run_src source-preview https://mock.local/bind/nactopus.json)
TOKEN=$(printf '%s' "$prev" | jq -r '.data.preview_token')
# Linux reads /proc/sys/kernel/random/boot_id before the environment fallback.
printf '%s\n' other-boot > "$TEST_TMP/other-boot-id"
stale=$(NACTOPUS_BOOT_ID_FILE="$TEST_TMP/other-boot-id" run_src source-confirm https://mock.local/bind/nactopus.json "$TOKEN" "$FP_B" || :)
printf '%s' "$stale" | jq -e '.ok == false and .code == "stale_preview"' >/dev/null
ok "preview token is bound to boot ID"
prev=$(run_src source-preview https://mock.local/bind/nactopus.json)
TOKEN=$(printf '%s' "$prev" | jq -r '.data.preview_token')
stale=$(run_src source-confirm https://mock.local/legacy/index.json "$TOKEN" "" || :)
printf '%s' "$stale" | jq -e '.ok == false and .code == "stale_preview"' >/dev/null
ok "preview token is bound to preview URL"
prev=$(NACTOPUS_SOURCE_TOKEN_TTL=0 run_src source-preview https://mock.local/bind/nactopus.json)
TOKEN=$(printf '%s' "$prev" | jq -r '.data.preview_token')
expired=$(run_src source-confirm https://mock.local/bind/nactopus.json "$TOKEN" "$FP_B" || :)
printf '%s' "$expired" | jq -e '.ok == false and .code == "expired_token"' >/dev/null
ok "expired preview token is rejected"
# Installed state binding: preview, then introduce a package dir.
prev=$(run_src source-preview https://mock.local/bind/nactopus.json)
TOKEN=$(printf '%s' "$prev" | jq -r '.data.preview_token')
mkdir -p "$TEST_ROOT/packages/changed_pkg"
printf '{"id":"changed_pkg","version":"1.0.0"}\n' > "$TEST_ROOT/packages/changed_pkg/manifest.json"
stale=$(run_src source-confirm https://mock.local/bind/nactopus.json "$TOKEN" "$FP_B" || :)
printf '%s' "$stale" | jq -e '.ok == false and .code == "stale_preview"' >/dev/null
ok "preview token is bound to installed state"
rm -rf "$TEST_ROOT/packages/changed_pkg"

echo "=== 6. GitHub onboarding, case dedupe and sibling latest assets ==="
mkdir -p "$FIXTURES/gh_owner_repo"
make_catalog "$FIXTURES/gh_owner_repo_nactopus.json" "GitHub Repo" gh_pkg
cp "$TEST_TMP/pub-b.pem" "$FIXTURES/gh_owner_repo_publisher.pub"
openssl dgst -sha256 -sign "$TEST_TMP/key-b.pem" -out "$FIXTURES/gh_owner_repo_nactopus.json.sig" "$FIXTURES/gh_owner_repo_nactopus.json"
prev=$(run_src source-preview owner/repo)
printf '%s' "$prev" | jq -e --arg fp "$FP_B" '.ok == true and .data.url == "https://github.com/owner/repo/releases/latest/download/nactopus.json" and .data.verified == true and .data.fingerprint == $fp' >/dev/null
ok "owner/repo preview resolves GitHub latest catalog and sibling assets"
TOKEN=$(printf '%s' "$prev" | jq -r '.data.preview_token')
conf=$(run_src source-confirm owner/repo "$TOKEN" "$FP_B")
printf '%s' "$conf" | jq -e '.ok == true and .data.source_id == "owner_repo"' >/dev/null
ok "GitHub source ID derived from owner/repo"
[ -f "$TEST_ROOT/etc/keys/owner_repo.pub" ] || fail_test "GitHub source key not pinned"
ok "GitHub source key pinned under etc/keys/SOURCE_ID.pub"
# Case-insensitive duplicate rejected at preview.
dup=$(run_src source-preview https://github.com/OWNER/REPO || :)
printf '%s' "$dup" | jq -e '.ok == false and .code == "invalid_input"' >/dev/null
ok "GitHub identities deduplicated case-insensitively"

echo "=== 7. Latest pair retry and signature failures ==="
# First latest signature is deliberately bad; second is valid.
rm -f "$TEST_TMP/mock-state/counts/gh_owner_repo_nactopus.json.sig"
cp "$TEST_TMP/pub-b.pem" "$FIXTURES/gh_owner_repo_publisher.pub"
mkdir -p "$FIXTURES/seq"
printf 'not-a-signature\n' > "$FIXTURES/seq/gh_owner_repo_nactopus.json.sig.1"
openssl dgst -sha256 -sign "$TEST_TMP/key-b.pem" -out "$FIXTURES/seq/gh_owner_repo_nactopus.json.sig.2" "$FIXTURES/gh_owner_repo_nactopus.json"
: > "$LOG"
# Remove existing owner_repo source so preview can run again.
run_src source-remove owner_repo >/dev/null
prev=$(run_src source-preview owner/repo)
printf '%s' "$prev" | jq -e '.ok == true and .data.verified == true' >/dev/null
ok "mismatched latest catalog/signature pair retried once as a unit"
assert_eq "$(grep -c '^https://github.com/owner/repo/releases/latest/download/nactopus.json$' "$LOG")" "2" "latest retry refetched catalog"
TOKEN=$(printf '%s' "$prev" | jq -r '.data.preview_token')
run_src source-confirm owner/repo "$TOKEN" "$FP_B" >/dev/null
rm -f "$FIXTURES/seq/gh_owner_repo_nactopus.json.sig.1" "$FIXTURES/seq/gh_owner_repo_nactopus.json.sig.2"

# Explicit URL tampered signature is bad_signature (no retry).
mkdir -p "$FIXTURES/tamper"
make_catalog "$FIXTURES/tamper/nactopus.json" "Tamper" tamper_pkg
cp "$TEST_TMP/pub-b.pem" "$FIXTURES/tamper/publisher.pub"
printf 'broken-signature\n' > "$FIXTURES/tamper/nactopus.json.sig"
tampered=$(run_src source-preview https://mock.local/tamper/nactopus.json || :)
printf '%s' "$tampered" | jq -e '.ok == false and .code == "bad_signature" and .data.http_status == 200 and (.data.retry_advice | length > 0)' >/dev/null
ok "tampered signature reported separately as bad_signature"

# Missing signature with a publisher key -> unsigned error.
mkdir -p "$FIXTURES/partial"
make_catalog "$FIXTURES/partial/nactopus.json" "Partial" partial_pkg
cp "$TEST_TMP/pub-b.pem" "$FIXTURES/partial/publisher.pub"
unsigned_err=$(run_src source-preview https://mock.local/partial/nactopus.json || :)
printf '%s' "$unsigned_err" | jq -e '.ok == false and .code == "unsigned"' >/dev/null
ok "missing signature with key reported as unsigned"
# Missing publisher key with signature -> unsigned error.
mkdir -p "$FIXTURES/nokey"
make_catalog "$FIXTURES/nokey/nactopus.json" "No Key" nokey_pkg
openssl dgst -sha256 -sign "$TEST_TMP/key-b.pem" -out "$FIXTURES/nokey/nactopus.json.sig" "$FIXTURES/nokey/nactopus.json"
unsigned_err=$(run_src source-preview https://mock.local/nokey/nactopus.json || :)
printf '%s' "$unsigned_err" | jq -e '.ok == false and .code == "unsigned"' >/dev/null
ok "missing publisher key with signature reported as unsigned"

echo "=== 8. Key rotation and stale cache ==="
# Sync demo source first, then rotate remote key and expect key_changed.
run_src sync >/dev/null
before_cache=$(sha256_file "$TEST_RUN/cache/sources/https_mock_local_demo_nactopus_json.json")
cp "$TEST_TMP/pub-b.pem" "$FIXTURES/demo/publisher.pub"
openssl dgst -sha256 -sign "$TEST_TMP/key-b.pem" -out "$FIXTURES/demo/nactopus.json.sig" "$FIXTURES/demo/nactopus.json"
run_src sync >/dev/null 2>&1 || :
rows=$(run_src sources)
printf '%s' "$rows" | jq -e 'any(.[]; .id == "https_mock_local_demo_nactopus_json" and .stale == true and .status == "stale" and .error_code == "key_changed" and .http_status == 200 and .last_success != null and .last_attempt != null and .verified == true)' >/dev/null
ok "key change rejected while last good verified cache is retained as stale"
prev_keychg=$(run_src source-preview https://mock.local/demo/nactopus.json || :)
printf '%s' "$prev_keychg" | jq -e '.ok == false and .code == "key_changed"' >/dev/null
ok "preview also rejects rotated publisher key against existing pin"
assert_eq "$(sha256_file "$TEST_RUN/cache/sources/https_mock_local_demo_nactopus_json.json")" "$before_cache" "stale cache bytes preserved on failure"
assert_eq "$(fp_of "$TEST_ROOT/etc/keys/https_mock_local_demo_nactopus_json.pub")" "$FP_A" "old pin preserved after key change"
jq -e 'any(.packages[]; .source_id == "https_mock_local_demo_nactopus_json" and .stale == true and .verified == true)' "$TEST_RUN/cache/index.json" >/dev/null
ok "stale last-good data remains visibly marked stale in merged catalog"
if NACTOPUS_ROOT="$TEST_ROOT" NACTOPUS_RUN="$TEST_RUN" JQ="$JQ_BIN" sh -c '. "$1"; sources_cache_installable "https_mock_local_demo_nactopus_json"' sh "$SRC"; then
    fail_test "stale source should not be installable"
fi
ok "stale source excluded from install/update candidate selection"
# Restore key and sync clean.
cp "$TEST_TMP/pub-a.pem" "$FIXTURES/demo/publisher.pub"
openssl dgst -sha256 -sign "$TEST_TMP/key-a.pem" -out "$FIXTURES/demo/nactopus.json.sig" "$FIXTURES/demo/nactopus.json"
run_src sync >/dev/null
rows=$(run_src sources)
printf '%s' "$rows" | jq -e 'any(.[]; .id == "https_mock_local_demo_nactopus_json" and .stale == false and .status == "synced" and .error_code == null and .error == "")' >/dev/null
ok "successful resync clears stale state and error"

# HTTP failure retains stale cache and reports status.
mkdir -p "$FIXTURES/control/demo"
printf '500\n' > "$FIXTURES/control/demo/nactopus.json.status"
rows_before=$(run_src sources | jq -r '.[] | select(.id == "https_mock_local_demo_nactopus_json") | .last_success')
run_src sync >/dev/null 2>&1 || :
rows=$(run_src sources)
printf '%s' "$rows" | jq -e --arg ls "$rows_before" 'any(.[]; .id == "https_mock_local_demo_nactopus_json" and .stale == true and .status == "stale" and .error_code == "http" and .http_status == 500 and .last_success == $ls and .last_attempt != null)' >/dev/null
ok "HTTP failure retains last success and reports HTTP status separately"
rm -f "$FIXTURES/control/demo/nactopus.json.status"
run_src sync >/dev/null

echo "=== 9. Discovery error classification ==="
# 404 on latest names nactopus.json and suggests explicit URL.
nf=$(run_src source-preview owner/missing || :)
printf '%s' "$nf" | jq -e '.ok == false and .code == "not_found" and .data.http_status == 404 and (.message | contains("nactopus.json")) and (.message | contains("explicit catalog URL")) and (.data.retry_advice | length > 0)' >/dev/null
ok "missing latest asset names nactopus.json and suggests explicit catalog URL"
# 429 Retry-After.
mkdir -p "$FIXTURES/control/rl"
printf '429\n' > "$FIXTURES/control/rl/nactopus.json.status"
printf '7\n' > "$FIXTURES/control/rl/nactopus.json.retry_after"
rl=$(run_src source-preview https://mock.local/rl/nactopus.json || :)
printf '%s' "$rl" | jq -e '.ok == false and .code == "rate_limited" and .data.http_status == 429 and .data.retry_after == 7 and (.data.retry_advice | contains("7"))' >/dev/null
ok "429 honors Retry-After with rate_limited classification"
# 500 HTTP.
mkdir -p "$FIXTURES/control/e500"
printf '500\n' > "$FIXTURES/control/e500/nactopus.json.status"
e5=$(run_src source-preview https://mock.local/e500/nactopus.json || :)
printf '%s' "$e5" | jq -e '.ok == false and .code == "http" and .data.http_status == 500' >/dev/null
ok "HTTP 500 classified separately with status"
# timeout / tls / offline curl exits.
for spec in "timeout 28" "tls 60" "offline 6"; do
    _code=${spec%% *}; _exit=${spec#* }
    mkdir -p "$FIXTURES/control/$_code"
    printf '%s\n' "$_exit" > "$FIXTURES/control/$_code/nactopus.json.curl_exit"
    _res=$(run_src source-preview "https://mock.local/$_code/nactopus.json" || :)
    printf '%s' "$_res" | jq -e --arg code "$_code" '.ok == false and .code == $code' >/dev/null
    ok "transport failure classified as $_code"
done
# too_large via size limit.
mkdir -p "$FIXTURES/big"
make_catalog "$FIXTURES/big/nactopus.json" "Big" big_pkg
dd if=/dev/zero of="$FIXTURES/big/nactopus.json" bs=1 count=4096 2>/dev/null || :
big=$(NACTOPUS_SOURCE_MAX_BYTES=100 run_src source-preview https://mock.local/big/nactopus.json || :)
printf '%s' "$big" | jq -e '.ok == false and .code == "too_large"' >/dev/null
ok "oversized catalog classified as too_large"
# invalid_catalog.
mkdir -p "$FIXTURES/badcat"
make_catalog "$FIXTURES/badcat/nactopus.json" "Bad Catalog" badcat_pkg
jq '.packages[0].version = "1.0"' "$FIXTURES/badcat/nactopus.json" > "$FIXTURES/badcat/tmp" && mv "$FIXTURES/badcat/tmp" "$FIXTURES/badcat/nactopus.json"
bad=$(run_src source-preview https://mock.local/badcat/nactopus.json || :)
printf '%s' "$bad" | jq -e '.ok == false and .code == "invalid_catalog" and .data.http_status == 200' >/dev/null
ok "malformed catalog classified as invalid_catalog"
# invalid catalog vectors from fixture contract (optional manifest fields).
mkdir -p "$FIXTURES/badcat2"
make_catalog "$FIXTURES/badcat2/nactopus.json" "Bad Catalog 2" badcat2_pkg
jq '.packages[0].category = "app" | .packages[0].entrypoint = "payload/../bad.qml"' "$FIXTURES/badcat2/nactopus.json" > "$FIXTURES/badcat2/tmp" && mv "$FIXTURES/badcat2/tmp" "$FIXTURES/badcat2/nactopus.json"
bad=$(run_src source-preview https://mock.local/badcat2/nactopus.json || :)
printf '%s' "$bad" | jq -e '.ok == false and .code == "invalid_catalog"' >/dev/null
ok "unsafe optional entrypoint rejected in catalog"
# invalid input.
inv=$(run_src source-preview 'https://user@github.com/o/r' || :)
printf '%s' "$inv" | jq -e '.ok == false and .code == "invalid_input"' >/dev/null
ok "malformed input reported as invalid_input"
# unavailable curl tool works from sourced helper without PATH.
nocurl=$(NACTOPUS_ROOT="$TEST_ROOT" NACTOPUS_RUN="$TEST_RUN" JQ="$JQ_BIN" sh -c 'PATH=/nonexistent; . "$1"; _c=$(sources_find_cmd curl 2>/dev/null || :); if [ -x "$ROOT/bin/curl" ]; then exit 9; fi; sources_fetch_once https://mock.local/demo/nactopus.json "$NACTOPUS_RUN/no-curl.out" 100 1; printf "%s" "$_SF_CODE"' sh "$SRC" 2>/dev/null || :)
# The bundled mock curl under $ROOT/bin/curl is preferred, so remove it briefly.
mv "$TEST_ROOT/bin/curl" "$TEST_TMP/curl.saved"
nocurl=$(NACTOPUS_ROOT="$TEST_ROOT" NACTOPUS_RUN="$TEST_RUN" JQ="$JQ_BIN" sh -c 'PATH=/nonexistent; . "$1"; sources_fetch_once https://mock.local/demo/nactopus.json "$NACTOPUS_RUN/no-curl.out" 100 1; printf "%s" "$_SF_CODE"' sh "$SRC" 2>/dev/null || :)
mv "$TEST_TMP/curl.saved" "$TEST_ROOT/bin/curl"
assert_eq "$nocurl" "offline" "missing curl tool fails cleanly as offline"

echo "=== 10. Migration, bindings, remove/disable ==="
# Stored legacy shorthand migrated with old normalizer preserving ID/binding.
MIG_TMP="$TEST_TMP/migrate"
mkdir -p "$MIG_TMP"
NACTOPUS_ROOT="$MIG_TMP" NACTOPUS_RUN="$MIG_TMP/run" JQ="$JQ_BIN" sh -c '. "$1"; .' sh "$SRC" 2>/dev/null || :
cat > "$MIG_TMP/etc_sources_new" <<'EOF'
{"schema_version":1,"sources":[{"id":"legacy_one","name":"Legacy","url":"https://github.com/Legacy/Repo","official":false,"enabled":true}]}
EOF
mkdir -p "$MIG_TMP/etc"
mv "$MIG_TMP/etc_sources_new" "$MIG_TMP/etc/sources.json"
NACTOPUS_ROOT="$MIG_TMP" NACTOPUS_RUN="$MIG_TMP/run" JQ="$JQ_BIN" MOCK_FIXTURES="$FIXTURES" sh -c '. "$1"; ensure_sources_file' sh "$SRC"
assert_eq "$(jq -r '.sources[0].url' "$MIG_TMP/etc/sources.json")" "https://raw.githubusercontent.com/Legacy/Repo/main/index.json" "stored GitHub shorthand migrated with old normalizer"
assert_eq "$(jq -r '.sources[0].id' "$MIG_TMP/etc/sources.json")" "legacy_one" "migration preserves saved source ID"
assert_eq "$(jq -r '.bindings.legacy_one' "$MIG_TMP/etc/sources.json")" "github:legacy/repo" "migration records origin binding"
assert_eq "$(jq -r '[.sources[] | select(.id == "nactopus")] | length' "$MIG_TMP/etc/sources.json")" "1" "migration seeds the built-in Nactopus source"
assert_eq "$(jq -r '.sources[] | select(.id == "nactopus") | .removable' "$MIG_TMP/etc/sources.json")" "false" "seeded Nactopus source is non-removable"

# Remove and re-add same origin preserves ID and pin.
run_src source-remove owner_repo >/dev/null
[ -f "$TEST_ROOT/etc/keys/owner_repo.pub" ] || fail_test "source removal deleted pinned key"
ok "source removal preserves key pin"
run_src source-add owner/repo >"$TEST_TMP/readd.json"
printf '%s' "$(cat "$TEST_TMP/readd.json")" | jq -e '.ok == true and .source_id == "owner_repo" and .url == "https://github.com/owner/repo/releases/latest/download/nactopus.json"' >/dev/null
ok "legacy source-add re-adds same origin with preserved ID and pin"
rows=$(run_src sources)
printf '%s' "$rows" | jq -e 'any(.[]; .id == "owner_repo" and .verified == true)' >/dev/null
ok "re-added source is verified through preserved pin"

# Different origin cannot inherit a removed source ID binding.
run_src source-remove https_mock_local_demo_nactopus_json >/dev/null
ID1=$(NACTOPUS_ROOT="$TEST_ROOT" NACTOPUS_RUN="$TEST_RUN" JQ="$JQ_BIN" sh -c '. "$1"; derive_source_id "$2"' sh "$SRC" "https://mock.local/foo/bar")
[ "$ID1" = "https_mock_local_foo_bar" ] || fail_test "unexpected derived ID $ID1"
NACTOPUS_ROOT="$TEST_ROOT" NACTOPUS_RUN="$TEST_RUN" JQ="$JQ_BIN" sh -c '
    . "$1"
    save_sources --arg id "$2" --arg ident "https://mock.local/foo/bar" \
      ".bindings = ((.bindings // {}) + {(\$id): \$ident})" "$SOURCES_FILE"
' sh "$SRC" "$ID1"
ID2=$(NACTOPUS_ROOT="$TEST_ROOT" NACTOPUS_RUN="$TEST_RUN" JQ="$JQ_BIN" sh -c '. "$1"; derive_source_id "$2"' sh "$SRC" "https://mock.local/foo/bar/")
assert_eq "$ID2" "https_mock_local_foo_bar_2" "removed origin binding blocks ID transfer to a different origin"

# Disable excludes from merged catalog and marks row disabled; enable restores.
run_src source-disable owner_repo >/dev/null
rows=$(run_src sources)
printf '%s' "$rows" | jq -e 'any(.[]; .id == "owner_repo" and .enabled == false and .status == "disabled")' >/dev/null
jq -e 'all(.packages[]; .source_id != "owner_repo")' "$TEST_RUN/cache/index.json" >/dev/null
ok "disabled source excluded from merged catalog"
run_src source-enable owner_repo >/dev/null
rows=$(run_src sources)
printf '%s' "$rows" | jq -e 'any(.[]; .id == "owner_repo" and .enabled == true and .status == "synced" and .verified == true)' >/dev/null
ok "enabling source restores verified cached catalog"

# Built-in Nactopus main source cannot be removed.
if run_src source-remove nactopus >"$TEST_TMP/rm-nactopus.out" 2>"$TEST_TMP/rm-nactopus.err"; then
    fail_test "nactopus source removal should fail"
fi
ok "built-in Nactopus source removal is rejected"
rows=$(run_src sources)
printf '%s' "$rows" | jq -e 'any(.[]; .id == "nactopus" and .removable == false)' >/dev/null
ok "built-in Nactopus source remains after rejected removal"

# Pre-installed Nactopus Demo Source can be disabled and removed cleanly.
run_src source-disable official >/dev/null
rows=$(run_src sources)
printf '%s' "$rows" | jq -e 'any(.[]; .id == "official" and .enabled == false and .status == "disabled")' >/dev/null
ok "official demo source can be disabled"
run_src source-enable official >/dev/null
run_src source-remove official >/dev/null
rows=$(run_src sources)
printf '%s' "$rows" | jq -e '([.[] | select(.id == "official")] | length == 0) and ([.[] | select(.id == "nactopus")] | length == 1)' >/dev/null
ok "official demo source can be removed cleanly while Nactopus remains"

echo "=== 11. Manual PEM provisioning for legacy feed ==="
mkdir -p "$FIXTURES/manual"
make_catalog "$FIXTURES/manual/index.json" "Manual Legacy" manual_pkg
openssl dgst -sha256 -sign "$TEST_TMP/key-a.pem" -out "$FIXTURES/manual/index.json.sig" "$FIXTURES/manual/index.json"
# No sibling publisher.pub: verify against pre-provisioned pin for derived ID.
MANUAL_ID=$(NACTOPUS_ROOT="$TEST_ROOT" NACTOPUS_RUN="$TEST_RUN" JQ="$JQ_BIN" sh -c '. "$1"; derive_source_id "$2"' sh "$SRC" "https://mock.local/manual/index.json")
mkdir -p "$TEST_ROOT/etc/keys"
cp "$TEST_TMP/pub-a.pem" "$TEST_ROOT/etc/keys/$MANUAL_ID.pub"
prev=$(run_src source-preview https://mock.local/manual/index.json)
printf '%s' "$prev" | jq -e --arg fp "$FP_A" '.ok == true and .data.verified == true and .data.fingerprint == $fp' >/dev/null
ok "manual PEM provisioning verifies signed legacy feed without remote publisher.pub"
TOKEN=$(printf '%s' "$prev" | jq -r '.data.preview_token')
conf=$(run_src source-confirm https://mock.local/manual/index.json "$TOKEN" "$FP_A")
printf '%s' "$conf" | jq -e --arg id "$MANUAL_ID" '.ok == true and .data.source_id == $id and .data.verified == true' >/dev/null
ok "manual pin confirmation reuses provisioned key"
rows=$(run_src sources)
printf '%s' "$rows" | jq -e --arg id "$MANUAL_ID" 'any(.[]; .id == $id and .verified == true and .browse_only == false)' >/dev/null
ok "manually provisioned source row is verified"

# IPC PEM preview shim: preview uses a temp PEM file, then daemon pins the same
# bytes before invoking source-confirm without the shim.
mkdir -p "$FIXTURES/manual2"
make_catalog "$FIXTURES/manual2/index.json" "Manual Shim" manual2_pkg
openssl dgst -sha256 -sign "$TEST_TMP/key-b.pem" -out "$FIXTURES/manual2/index.json.sig" "$FIXTURES/manual2/index.json"
cp "$TEST_TMP/pub-b.pem" "$TEST_TMP/ipc-request.pem"
MANUAL2_ID=$(NACTOPUS_ROOT="$TEST_ROOT" NACTOPUS_RUN="$TEST_RUN" JQ="$JQ_BIN" sh -c '. "$1"; derive_source_id "$2"' sh "$SRC" "https://mock.local/manual2/index.json")
prev=$(NACTOPUS_ROOT="$TEST_ROOT" NACTOPUS_RUN="$TEST_RUN" JQ="$JQ_BIN" NACTOPUS_SOURCES_MAIN=0 NACTOPUS_TEST_PEM="$TEST_TMP/ipc-request.pem" sh -c '
    . "$1"
    source_key_file() {
        _i_id=$1
        if [ -r "$ROOT/etc/keys/$_i_id.pub" ]; then printf "%s" "$ROOT/etc/keys/$_i_id.pub"; return 0; fi
        printf "%s" "$NACTOPUS_TEST_PEM"
    }
    source_preview "$2"
' sh "$SRC" "https://mock.local/manual2/index.json")
printf '%s' "$prev" | jq -e --arg fp "$FP_B" '.ok == true and .data.verified == true and .data.fingerprint == $fp' >/dev/null
TOKEN=$(printf '%s' "$prev" | jq -r '.data.preview_token')
# Simulate IPC daemon pinning before source-confirm.
cp "$TEST_TMP/pub-b.pem" "$TEST_ROOT/etc/keys/$MANUAL2_ID.pub"
conf=$(run_src source-confirm https://mock.local/manual2/index.json "$TOKEN" "$FP_B")
printf '%s' "$conf" | jq -e --arg id "$MANUAL2_ID" '.ok == true and .data.source_id == $id and .data.verified == true' >/dev/null
ok "IPC PEM preview shim and pre-confirm pin transition confirm cleanly"

echo "=== 12. Optional signing: explicit unsigned approval and non-downgrade ==="
# Unsigned third-party feed starts untrusted (browse-only), then becomes
# installable only after one-time approval bound to its canonical URL.
mkdir -p "$FIXTURES/unsigned_approved"
make_catalog "$FIXTURES/unsigned_approved/index.json" "Community Unsigned" unsigned_pkg
U_URL="https://mock.local/unsigned_approved/index.json"
prev=$(run_src source-preview "$U_URL")
printf '%s' "$prev" | jq -e '.ok == true and .data.verified == false and .data.fingerprint == null and .data.trusted_unsigned == false and .data.install_allowed == false' >/dev/null
ok "unsigned third-party preview is untrusted and not install_allowed"
TOKEN=$(printf '%s' "$prev" | jq -r '.data.preview_token')
conf=$(run_src source-confirm "$U_URL" "$TOKEN" "")
printf '%s' "$conf" | jq -e '.ok == true and .data.verified == false and .data.trusted_unsigned == false and .data.install_allowed == false' >/dev/null
ok "unsigned third-party confirm without approval env stays browse-only"
SID_U=$(printf '%s' "$conf" | jq -r '.data.source_id')
jq -e --arg id "$SID_U" '([.sources[] | select(.id == $id)][0].trusted_unsigned // false) == false' "$TEST_ROOT/etc/sources.json" >/dev/null
ok "unapproved unsigned third-party confirm persists no trusted_unsigned approval"
run_src sync >/dev/null
rows=$(run_src sources)
printf '%s' "$rows" | jq -e --arg id "$SID_U" 'any(.[]; .id == $id and .verified == false and .trusted_unsigned == false and .install_allowed == false and .browse_only == true and .signature_status == "unsigned" and .status == "synced")' >/dev/null
ok "unapproved third-party unsigned row remains non-installable after sync"
if NACTOPUS_ROOT="$TEST_ROOT" NACTOPUS_RUN="$TEST_RUN" JQ="$JQ_BIN" sh -c '. "$1"; sources_cache_installable "$2"' sh "$SRC" "$SID_U"; then
    fail_test "unapproved unsigned third-party source should not be installable"
fi
ok "unapproved unsigned third-party source excluded from install candidates"

# Existing untrusted unsigned third-party feeds can be reapproved through the
# same preview/source-confirm flow, bound to their canonical URL.
prev=$(run_src source-preview "$U_URL")
printf '%s' "$prev" | jq -e '.ok == true and .data.existing == true and .data.reapprove == true and .data.verified == false and .data.trusted_unsigned == false and .data.install_allowed == false' >/dev/null
ok "existing untrusted unsigned source preview offers explicit reapproval"
TOKEN=$(printf '%s' "$prev" | jq -r '.data.preview_token')
rejected=$(run_src source-confirm "$U_URL" "$TOKEN" "" || :)
printf '%s' "$rejected" | jq -e '.ok == false and .code == "unsigned"' >/dev/null
ok "reapproval without NACTOPUS_APPROVE_UNSIGNED=1 is rejected"
jq -e --arg id "$SID_U" '([.sources[] | select(.id == $id)][0].trusted_unsigned // false) == false' "$TEST_ROOT/etc/sources.json" >/dev/null
ok "rejected reapproval left its trusted state unchanged"
prev=$(run_src source-preview "$U_URL")
TOKEN=$(printf '%s' "$prev" | jq -r '.data.preview_token')
conf=$(run_src_approve source-confirm "$U_URL" "$TOKEN" "")
printf '%s' "$conf" | jq -e '.ok == true and .data.verified == false and .data.trusted_unsigned == true and .data.install_allowed == true and .data.reapproved == true' >/dev/null
ok "source-confirm with NACTOPUS_APPROVE_UNSIGNED=1 approves existing unsigned third-party source"
assert_eq "$(printf '%s' "$conf" | jq -r '.data.source_id')" "$SID_U" "reapproval preserves existing source ID"
[ "$(jq -r '.sources | map(select(.id == "'"$SID_U"'")) | length' "$TEST_ROOT/etc/sources.json")" = "1" ] || fail_test "reapproval duplicated source record"
ok "reapproval updates the existing source record instead of duplicating it"
jq -e --arg id "$SID_U" --arg url "$U_URL" '([.sources[] | select(.id == $id)][0]) as $s | $s.trusted_unsigned == true and $s.trusted_unsigned_url == $url and $s.official == false and $s.url == $url' "$TEST_ROOT/etc/sources.json" >/dev/null
ok "approval persists trusted_unsigned=true bound to canonical URL"
jq -e --arg url "$U_URL" '.unsigned_approvals[$url] == true' "$TEST_ROOT/etc/sources.json" >/dev/null
ok "approval is also recorded once per canonical URL"
[ ! -e "$TEST_ROOT/etc/keys/$SID_U.pub" ] || fail_test "approved unsigned source fabricated a key pin"
ok "unsigned approval creates no key pin"
run_src sync >/dev/null
rows=$(run_src sources)
printf '%s' "$rows" | jq -e --arg id "$SID_U" 'any(.[]; .id == $id and .verified == false and .trusted_unsigned == true and .install_allowed == true and .browse_only == false and .unsigned == true and .signature_status == "unsigned" and .stale == false and .status == "synced")' >/dev/null
ok "approved unsigned third-party row emits trusted_unsigned=true and install_allowed=true with verified=false"
jq -e --arg id "$SID_U" 'any(.packages[]; .id == "unsigned_pkg" and .source_id == $id and .verified == false and .trusted_unsigned == true and .install_allowed == true and .browse_only == false and .unsigned == true and .stale == false)' "$TEST_RUN/cache/index.json" >/dev/null
ok "approved unsigned third-party catalog package emits trusted_unsigned=true and install_allowed=true"
if NACTOPUS_ROOT="$TEST_ROOT" NACTOPUS_RUN="$TEST_RUN" JQ="$JQ_BIN" sh -c '. "$1"; sources_cache_installable "$2"' sh "$SRC" "$SID_U"; then
    ok "approved unsigned third-party source passes installability check"
else
    fail_test "approved unsigned third-party source should be installable"
fi
# Stale approved unsigned data is never installable.
mkdir -p "$FIXTURES/control/unsigned_approved"
printf '500\n' > "$FIXTURES/control/unsigned_approved/index.json.status"
run_src sync >/dev/null 2>&1 || :
rm -f "$FIXTURES/control/unsigned_approved/index.json.status"
rows=$(run_src sources)
printf '%s' "$rows" | jq -e --arg id "$SID_U" 'any(.[]; .id == $id and .stale == true and .status == "stale" and .error_code == "http" and .verified == false and .trusted_unsigned == true and .install_allowed == false and .browse_only == false)' >/dev/null
ok "stale approved unsigned third-party row is not install_allowed"
jq -e --arg id "$SID_U" 'any(.packages[]; .source_id == $id and .stale == true and .verified == false and .trusted_unsigned == true and .install_allowed == false)' "$TEST_RUN/cache/index.json" >/dev/null
ok "stale approved unsigned catalog packages are not install_allowed"
if NACTOPUS_ROOT="$TEST_ROOT" NACTOPUS_RUN="$TEST_RUN" JQ="$JQ_BIN" sh -c '. "$1"; sources_cache_installable "$2"' sh "$SRC" "$SID_U"; then
    fail_test "stale approved unsigned source should not be installable"
fi
ok "stale approved unsigned source excluded from install candidates"
run_src sync >/dev/null

# Legacy source-add must not auto-approve unsigned sources even if the coarse
# environment variable is present.
mkdir -p "$FIXTURES/unsigned_noauto"
make_catalog "$FIXTURES/unsigned_noauto/index.json" "No Auto Trust" noauto_pkg
NOAUTO_URL="https://mock.local/unsigned_noauto/index.json"
added=$(run_src_approve source-add "$NOAUTO_URL")
printf '%s' "$added" | jq -e '.ok == true and .verified == false and .trusted_unsigned == false and .install_allowed == false' >/dev/null
ok "legacy source-add never auto-trusts unsigned third party despite approval env"
SID_NOAUTO=$(printf '%s' "$added" | jq -r '.source_id')
jq -e --arg id "$SID_NOAUTO" --arg url "$NOAUTO_URL" '([.sources[] | select(.id == $id)][0].trusted_unsigned // false) == false and ((.unsigned_approvals // {})[$url] // false) == false' "$TEST_ROOT/etc/sources.json" >/dev/null
ok "legacy unsigned source-add persists no trusted_unsigned approval"
run_src sync >/dev/null
rows=$(run_src sources)
printf '%s' "$rows" | jq -e --arg id "$SID_NOAUTO" 'any(.[]; .id == $id and .verified == false and .trusted_unsigned == false and .install_allowed == false and .browse_only == true)' >/dev/null
ok "legacy unsigned third-party source stays browse-only"

# Removing and re-adding the same canonical URL retains its one-time approval.
run_src source-remove "$SID_U" >/dev/null
readd=$(run_src source-add "$U_URL")
printf '%s' "$readd" | jq -e '.ok == true and .source_id == "'"$SID_U"'" and .trusted_unsigned == true and .install_allowed == true' >/dev/null
ok "one-time approval bound to canonical URL survives remove and re-add"
run_src sync >/dev/null

# Tampering the record URL breaks the canonical-URL binding.
TAMPER_ROOT="$TEST_TMP/tamper-root"
TAMPER_RUN="$TEST_TMP/tamper-run"
mkdir -p "$TAMPER_ROOT/bin" "$TAMPER_ROOT/etc" "$TAMPER_RUN"
cp "$TEST_ROOT/bin/curl" "$TAMPER_ROOT/bin/curl"
cat > "$TAMPER_ROOT/etc/sources.json" <<'EOF'
{"schema_version":1,"sources":[
 {"id":"approved_moved","name":"Moved","url":"https://mock.local/moved/index.json","official":false,"enabled":true,"trusted_unsigned":true,"trusted_unsigned_url":"https://mock.local/unsigned_approved/index.json"}
]}
EOF
rows=$(run_src_alt "$TAMPER_ROOT" "$TAMPER_RUN" sources)
printf '%s' "$rows" | jq -e '(map(select(.id == "approved_moved"))[0]) as $r | $r.trusted_unsigned == false and $r.install_allowed == false and $r.browse_only == true' >/dev/null
ok "trusted_unsigned approval does not transfer when record URL changes"

# Pinned/invalid signatures on an approved unsigned source must not downgrade.
mkdir -p "$TEST_ROOT/etc/keys"
cp "$TEST_TMP/pub-b.pem" "$TEST_ROOT/etc/keys/$SID_U.pub"
run_src sync >/dev/null 2>&1 || :
rows=$(run_src sources)
printf '%s' "$rows" | jq -e --arg id "$SID_U" 'any(.[]; .id == $id and .stale == true and .status == "stale" and .error_code == "unsigned" and .verified == false and .trusted_unsigned == false and .install_allowed == false and .browse_only == true)' >/dev/null
ok "pinning an approved unsigned source stops unsigned downgrade when signature is missing"
jq -e --arg id "$SID_U" 'any(.packages[]; .source_id == $id and .stale == true and .verified == false and .trusted_unsigned == false and .install_allowed == false)' "$TEST_RUN/cache/index.json" >/dev/null
ok "stale catalog for pinned unsigned-approved source is not install_allowed"
printf 'bad-signature\n' > "$FIXTURES/unsigned_approved/index.json.sig"
run_src sync >/dev/null 2>&1 || :
rows=$(run_src sources)
printf '%s' "$rows" | jq -e --arg id "$SID_U" 'any(.[]; .id == $id and .stale == true and .error_code == "bad_signature" and .verified == false and .trusted_unsigned == false and .install_allowed == false)' >/dev/null
ok "invalid signature on pinned approved source is bad_signature and not install_allowed"
openssl dgst -sha256 -sign "$TEST_TMP/key-b.pem" -out "$FIXTURES/unsigned_approved/index.json.sig" "$FIXTURES/unsigned_approved/index.json"
run_src sync >/dev/null
rows=$(run_src sources)
printf '%s' "$rows" | jq -e --arg id "$SID_U" 'any(.[]; .id == $id and .status == "synced" and .stale == false and .verified == true and .trusted_unsigned == false and .install_allowed == true and .signature_status == "verified")' >/dev/null
ok "valid pinned signature verifies cryptographically and clears trusted_unsigned"
jq -e --arg id "$SID_U" 'any(.packages[]; .source_id == $id and .verified == true and .trusted_unsigned == false and .install_allowed == true and .stale == false)' "$TEST_RUN/cache/index.json" >/dev/null
ok "verified signed catalog package emits verified=true and trusted_unsigned=false"
printf 'bad-signature\n' > "$FIXTURES/unsigned_approved/index.json.sig"
run_src sync >/dev/null 2>&1 || :
rows=$(run_src sources)
printf '%s' "$rows" | jq -e --arg id "$SID_U" 'any(.[]; .id == $id and .stale == true and .status == "stale" and .error_code == "bad_signature" and .verified == true and .trusted_unsigned == false and .install_allowed == false and .browse_only == false)' >/dev/null
ok "invalid signature after prior verification retains stale last-good data but is not install_allowed"
jq -e --arg id "$SID_U" 'any(.packages[]; .source_id == $id and .stale == true and .verified == true and .trusted_unsigned == false and .install_allowed == false and .browse_only == false)' "$TEST_RUN/cache/index.json" >/dev/null
ok "stale last-good verified catalog package is not install_allowed"
if NACTOPUS_ROOT="$TEST_ROOT" NACTOPUS_RUN="$TEST_RUN" JQ="$JQ_BIN" sh -c '. "$1"; sources_cache_installable "$2"' sh "$SRC" "$SID_U"; then
    fail_test "stale tampered approved source should not be installable"
fi
ok "stale tampered approved source excluded from install candidates"
openssl dgst -sha256 -sign "$TEST_TMP/key-b.pem" -out "$FIXTURES/unsigned_approved/index.json.sig" "$FIXTURES/unsigned_approved/index.json"
run_src sync >/dev/null

echo "=== Summary ==="
printf 'PASS=%s FAIL=%s\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
