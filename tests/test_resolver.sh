#!/bin/sh
# Owner suite for daemon/resolve.jq and the transaction plan/apply contract.
set -eu

REPO_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
RESOLVE="$REPO_DIR/daemon/resolve.jq"
PKG_SCRIPT="$REPO_DIR/daemon/nactopus-pkg.sh"
FIXTURE="$REPO_DIR/tests/fixtures/first-release.json"

TEST_TMP=$(mktemp -d "${TMPDIR:-/tmp}/nactopus-resolver.XXXXXX")
trap 'rm -rf "$TEST_TMP"' EXIT HUP INT TERM

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); printf '[PASS] %s\n' "$1"; }
fail_test() { FAIL=$((FAIL + 1)); printf '[FAIL] %s\n' "$1" >&2; exit 1; }
assert_ok() { printf '%s' "$2" | jq -e "$1" >/dev/null 2>&1 || fail_test "$3: $2"; ok "$3"; }

# Package fixture helpers -----------------------------------------------------
pkgjson() { # id ver source extra-json
    _pj_extra=${4:-}; [ -n "$_pj_extra" ] || _pj_extra='{}'
    jq -cn --arg id "$1" --arg ver "$2" --arg sid "$3" --argjson extra "$_pj_extra" '{
        id:$id, version:$ver, source_id:$sid, source_verified:true, source_install_allowed:true,
        category:"utility", firmware:["44.07.33.32"], hardware:[],
        conflicts:[], requires_reboot:false, settings_schema:[]
    } + $extra'
}
resolve() { printf '%s' "$1" | jq -c -f "$RESOLVE"; }
input_json() { # operation pkg sid installed-json catalog-json [manager] [fw] [hw]
    _ij_inst=${4:-}; [ -n "$_ij_inst" ] || _ij_inst='[]'
    _ij_cat=${5:-}; [ -n "$_ij_cat" ] || _ij_cat='[]'
    _ij_mgr=${6:-}; [ -n "$_ij_mgr" ] || _ij_mgr=0.2.1
    _ij_fw=${7:-}; [ -n "$_ij_fw" ] || _ij_fw=44.07.33.32
    _ij_hw=${8:-}; [ -n "$_ij_hw" ] || _ij_hw='["vp2"]'
    jq -cn --arg op "$1" --arg pkg "${2:-}" --arg sid "${3:-}" \
        --argjson inst "$_ij_inst" --argjson cat "$_ij_cat" \
        --arg mgr "$_ij_mgr" --arg fw "$_ij_fw" --argjson hw "$_ij_hw" '{
        operation:$op,
        pkg:(if $pkg == "" then null else $pkg end),
        source_id:(if $sid == "" then null else $sid end),
        manager_version:$mgr, firmware:$fw, hardware:$hw,
        installed:$inst, catalog:$cat
    }'
}

echo "=== 1. Shared first-release frozen vectors ==="
valid=$(jq -c '{mode:"validate", package:.valid}' "$FIXTURE")
assert_ok '.ok == true and .data.package.entrypoint == "payload/Main.qml" and .data.package.depends[0].id == "base" and .data.package.lockstep[0] == "base" and .data.package.min_manager == "0.2.1"' "$(resolve "$valid")" "valid optional fields vector accepted"
i=0
while [ "$i" -lt "$(jq '.invalid | length' "$FIXTURE")" ]; do
    inv=$(jq -c --argjson i "$i" '{mode:"validate", package:.invalid[$i]}' "$FIXTURE")
    assert_ok '.ok == false and .code == "invalid_manifest" and (.data | type) == "object"' "$(resolve "$inv")" "invalid optional fields vector $i rejected"
    i=$((i + 1))
done

echo "=== 2. Versions and constraints ==="
# 1.10.0 > 1.9.9 and boundary equality, through installed dependency preference.
base19=$(pkgjson base 1.9.9 s '{"enabled":true}')
base110=$(pkgjson base 1.10.0 s '{}')
root=$(pkgjson app 1.0.0 s '{"depends":[{"id":"base","version":">=1.10.0"}]}')
assert_ok '.ok == true and (.data.steps | length) == 2 and .data.steps[0].action == "update" and .data.steps[0].pkg == "base" and .data.steps[0].to_version == "1.10.0"' \
    "$(resolve "$(input_json install app "" "[$base19]" "[$root,$base110]")")" "1.10.0 satisfies >=1.10.0 while 1.9.9 does not"
base_eq=$(pkgjson base 1.9.9 s '{"enabled":true}')
root_eq=$(pkgjson app 1.0.0 s '{"depends":[{"id":"base","version":">=1.9.9,<=1.9.9"}]}')
assert_ok '.ok == true and (.data.steps | length) == 1 and .data.steps[0].pkg == "app"' \
    "$(resolve "$(input_json install app "" "[$base_eq]" "[$root_eq]")")" "boundary equality prefers installed dependency"
for bad in '>=1.0.0, <2.0.0' '>=2.0.0,<1.0.0' '>=1.0.0,*' '>=1.0.0,<2' '>=01.0.0' '>=1.0.0,>=1.0.0' '=1.0.0,>1.0.0,<1.0.1'; do
    obj=$(jq -cn --arg c "$bad" '{mode:"validate", package:{depends:[{id:"base",version:$c}]}}')
    assert_ok '.ok == false and .code == "invalid_manifest"' "$(resolve "$obj")" "invalid constraint rejected: $bad"
done
selfref=$(jq -cn '{mode:"validate", package:{id:"a",depends:[{id:"a",version:">=1.0.0"}]}}')
assert_ok '.ok == false' "$(resolve "$selfref")" "self dependency rejected"
dupdeps=$(jq -cn '{mode:"validate", package:{id:"a",depends:[{id:"b",version:">=1.0.0"},{id:"b",version:">=1.0.0"}]}}')
assert_ok '.ok == false' "$(resolve "$dupdeps")" "duplicate dependencies rejected"
lockmissing=$(jq -cn '{mode:"validate", package:{id:"a",depends:[],lockstep:["b"]}}')
assert_ok '.ok == false' "$(resolve "$lockmissing")" "lockstep must reference direct dependency"

echo "=== 3. Graph solving, ordering and errors ==="
a=$(pkgjson a 1.0.0 s '{"depends":[{"id":"b","version":">=1.0.0"}]}')
b=$(pkgjson b 1.0.0 s '{}')
assert_ok '.ok == true and [.data.steps[].pkg] == ["b","a"] and .data.steps[0].reason == "dependency" and .data.steps[1].reason == "requested"' \
    "$(resolve "$(input_json install a "" '[]' "[$a,$b]")")" "dependencies ordered before requested install"
assert_ok '.ok == false and .code == "missing_version" and .data.blocking_id == "b" and (.data.required | contains(">=1.0.0")) and (.data.available | type) == "array" and (.data.remedy | length) > 0' \
    "$(resolve "$(input_json install a "" '[]' "[$a]")")" "missing dependency returns blocker, versions and remedy"
cyc_a=$(pkgjson a 1.0.0 s '{"depends":[{"id":"b","version":">=1.0.0"}]}')
cyc_b=$(pkgjson b 1.0.0 s '{"depends":[{"id":"a","version":">=1.0.0"}]}')
assert_ok '.ok == false and .code == "dependency_cycle" and .data.path == ["a","b","a"]' \
    "$(resolve "$(input_json install a "" '[]' "[$cyc_a,$cyc_b]")")" "dependency cycle reports path"
conf_a=$(pkgjson a 1.0.0 s '{"conflicts":["b"]}')
inst_b=$(pkgjson b 1.0.0 s '{"enabled":true}')
assert_ok '.ok == false and .code == "conflict" and (.data.remedy | length) > 0' \
    "$(resolve "$(input_json install a "" "[$inst_b]" "[$conf_a,$inst_b]")")" "either-direction conflict rejected"
down=$(resolve "$(input_json update a "" "[$(pkgjson a 2.0.0 s '{"enabled":true}')]" "[$(pkgjson a 1.0.0 s)]")")
assert_ok '.ok == false and .code == "implicit_downgrade"' "$down" "implicit downgrade rejected"
col=$(resolve "$(input_json install a "" '[]' "[$(pkgjson a 1.0.0 s1),$(pkgjson a 1.0.0 s2)]")")
assert_ok '.ok == false and .code == "cross_source_collision"' "$col" "cross-source ID collision rejected"
stale=$(pkgjson a 1.0.0 s '{"source_stale":true,"source_install_allowed":true}')
assert_ok '.ok == false and .code == "source_unverified" and (.message | contains("stale"))' "$(resolve "$(input_json install a "" '[]' "[$stale]")")" "stale source excluded from new installs"
unverified=$(pkgjson a 1.0.0 s '{"source_verified":false,"source_install_allowed":false}')
assert_ok '.ok == false and .code == "source_unverified" and (.message | contains("browse-only"))' "$(resolve "$(input_json install a "" '[]' "[$unverified]")")" "unsigned/unapproved source excluded from new installs"
approved=$(pkgjson a 1.0.0 s '{"source_verified":false,"source_install_allowed":true}')
assert_ok '.ok == true and .data.steps[0].action == "install" and .data.steps[0].pkg == "a"' \
    "$(resolve "$(input_json install a "" '[]' "[$approved]")")" "explicitly approved unsigned source is installable"
claim=$(pkgjson a 1.0.0 s '{"source_verified":true,"source_install_allowed":false,"install_allowed":true,"source_stale":false,"source_key_changed":false}')
assert_ok '.ok == false and .code == "source_unverified" and (.message | contains("browse-only"))' \
    "$(resolve "$(input_json install a "" '[]' "[$claim]")")" "catalog install_allowed claim cannot override trusted local value"
claim_missing=$(pkgjson a 1.0.0 s '{"source_verified":true,"install_allowed":true}' | jq -c 'del(.source_install_allowed)')
assert_ok '.ok == false and .code == "source_unverified"' \
    "$(resolve "$(input_json install a "" '[]' "[$claim_missing]")")" "missing trusted source_install_allowed fails closed"
keychg=$(pkgjson a 1.0.0 s '{"source_install_allowed":true,"source_key_changed":true}')
assert_ok '.ok == false and .code == "source_unverified" and (.message | contains("key changed"))' \
    "$(resolve "$(input_json install a "" '[]' "[$keychg]")")" "pinned key mismatch remains blocked"
disabled=$(pkgjson a 1.0.0 s '{"source_install_allowed":true,"source_enabled":false}')
assert_ok '.ok == false and .code == "source_unverified" and (.message | contains("disabled"))' \
    "$(resolve "$(input_json install a "" '[]' "[$disabled]")")" "disabled source remains blocked"
unverified_dep=$(pkgjson a 1.0.0 s '{"depends":[{"id":"b","version":">=1.0.0"}]}')
unsigned_dep=$(pkgjson b 1.0.0 s '{"source_verified":false,"source_install_allowed":false}')
assert_ok '.ok == false and .code == "source_unverified" and .data.blocking_id == "b"' "$(resolve "$(input_json install a "" '[]' "[$unverified_dep,$unsigned_dep]")")" "unapproved unsigned dependency rejected"
approved_dep=$(pkgjson a 1.0.0 s '{"depends":[{"id":"b","version":">=1.0.0"}],"source_verified":false,"source_install_allowed":true}')
approved_b=$(pkgjson b 1.0.0 s '{"source_verified":false,"source_install_allowed":true}')
assert_ok '.ok == true and [.data.steps[].pkg] == ["b","a"]' \
    "$(resolve "$(input_json install a "" '[]' "[$approved_dep,$approved_b]")")" "approved unsigned dependency resolves"
upd_unapproved=$(resolve "$(input_json update a "" "[$(pkgjson a 1.0.0 s '{"enabled":true}')]" "[$(pkgjson a 2.0.0 s '{"source_verified":false,"source_install_allowed":false}')]")")
assert_ok '.ok == false and .code == "source_unverified"' "$upd_unapproved" "update from unapproved unsigned source rejected"
upd_approved=$(resolve "$(input_json update a "" "[$(pkgjson a 1.0.0 s '{"enabled":true}')]" "[$(pkgjson a 2.0.0 s '{"source_verified":false,"source_install_allowed":true}')]")")
assert_ok '.ok == true and .data.steps[0].action == "update" and .data.steps[0].to_version == "2.0.0"' "$upd_approved" "update from approved unsigned source resolves"
floor=$(pkgjson a 1.0.0 s '{"min_manager":"0.3.0"}')
assert_ok '.ok == false and .code == "manager_too_old" and .data.blocking_id == "a" and .data.required == "0.3.0"' \
    "$(resolve "$(input_json install a "" '[]' "[$floor]" 0.2.1)")" "manager floor enforced"
fw=$(pkgjson a 1.0.0 s '{"firmware":["99.0.0"]}')
assert_ok '.ok == false and .code == "firmware_incompatible"' "$(resolve "$(input_json install a "" '[]' "[$fw]")")" "exact firmware enforced"
hw=$(pkgjson a 1.0.0 s '{"hardware":["vp2"]}')
assert_ok '.ok == false and .code == "hardware_incompatible"' "$(resolve "$(input_json install a "" '[]' "[$hw]" 0.2.1 44.07.33.32 '[]')")" "unknown hardware fails restricted package"

echo "=== 4. Lockstep, reverse constraints and state guards ==="
la1=$(pkgjson locka 1.0.0 s '{"depends":[{"id":"lockb","version":"=1.0.0"}],"lockstep":["lockb"],"enabled":true}')
lb1=$(pkgjson lockb 1.0.0 s '{"enabled":true}')
la2=$(pkgjson locka 2.0.0 s '{"depends":[{"id":"lockb","version":"=2.0.0"}],"lockstep":["lockb"]}')
lb2=$(pkgjson lockb 2.0.0 s '{}')
assert_ok '.ok == true and ([.data.steps[].pkg] | sort) == ["locka","lockb"] and all(.data.steps[]; .to_version == "2.0.0")' \
    "$(resolve "$(input_json update locka "" "[$la1,$lb1]" "[$la2,$lb2]")")" "lockstep update expands to dependency"
assert_ok '.ok == true and ([.data.steps[].pkg] | sort) == ["locka","lockb"] and all(.data.steps[]; .to_version == "2.0.0")' \
    "$(resolve "$(input_json update lockb "" "[$la1,$lb1]" "[$la2,$lb2]")")" "lockstep update expands in reverse"
missing_lock=$(resolve "$(input_json update locka "" "[$la1,$lb1]" "[$la2,$(pkgjson lockb 1.5.0 s)]")")
assert_ok '.ok == false and .code == "missing_version" and .data.blocking_id == "lockb"' "$missing_lock" "lockstep mismatch reports blocking package"
app_rev=$(pkgjson app 1.0.0 s '{"enabled":true,"depends":[{"id":"a","version":"<2.0.0"}]}')
rev=$(resolve "$(input_json update a "" "[$app_rev,$(pkgjson a 1.0.0 s '{"enabled":true}')]" "[$app_rev,$(pkgjson a 2.0.0 s)]")")
assert_ok '.ok == false and .code == "missing_version" and .data.required == "<2.0.0"' "$rev" "reverse dependent constraint blocks incompatible update"
preq=$(pkgjson p 1.0.0 s '{"enabled":false,"depends":[{"id":"q","version":">=1.0.0"}]}')
qreq=$(pkgjson q 1.0.0 s '{"enabled":false}')
assert_ok '.ok == true and [.data.steps[] | .pkg + ":" + .action] == ["q:enable","p:enable"] and [.data.steps[].reason] == ["prerequisite","requested"]' \
    "$(resolve "$(input_json enable p "" "[$preq,$qreq]" "[$preq,$qreq]")")" "enable prerequisites first"
block_disable=$(resolve "$(input_json disable q "" "[$(pkgjson p 1.0.0 s '{"enabled":true,"depends":[{"id":"q","version":">=1.0.0"}]}'),$qreq]" '[]')")
assert_ok '.ok == false and .code == "dependent_in_use"' "$block_disable" "disable blocked by enabled dependent"
block_uninstall=$(resolve "$(input_json uninstall q "" "[$(pkgjson p 1.0.0 s '{"enabled":false,"depends":[{"id":"q","version":">=1.0.0"}]}'),$qreq]" '[]')")
assert_ok '.ok == false and .code == "dependent_in_use"' "$block_uninstall" "uninstall blocked by installed dependent"
ua=$(pkgjson a 1.0.0 s '{"enabled":true}')
ua2=$(pkgjson a 2.0.0 s '{}')
assert_ok '.ok == true and (.data.steps | length) == 1 and .data.steps[0].reason == "update_available"' \
    "$(resolve "$(input_json update_all "" "" "[$ua]" "[$ua2]")")" "update_all plans one graph"
oldcfg=$(jq -cn '{id:"a",version:"1.0.0",source_id:"s",source_verified:true,category:"utility",firmware:["44.07.33.32"],hardware:[],conflicts:[],requires_reboot:false,settings_schema:[{"key":"x","label":"X","type":"toggle","default":true}],settings_values:{"x":true,"gone":1},"enabled":true}')
newsch=$(jq -cn '{id:"a",version:"2.0.0",source_id:"s",source_verified:true,source_install_allowed:true,category:"utility",firmware:["44.07.33.32"],hardware:[],conflicts:[],requires_reboot:false,settings_schema:[{"key":"x","label":"X","type":"toggle","default":true}]}')
assert_ok '.ok == true and (.data.warnings | length) == 1 and (.data.warnings[0] | contains("gone"))' \
    "$(resolve "$(input_json update a "" "[$oldcfg]" "[$newsch]")")" "settings reset warning reported"

echo "=== 5. CLI plan/apply transaction smoke ==="
ROOT="$TEST_TMP/root"; RUN="$TEST_TMP/run"; FIX="$TEST_TMP/fixtures"
mkdir -p "$ROOT/bin" "$ROOT/etc" "$ROOT/daemon" "$ROOT/ui" "$RUN" "$FIX"
cp "$REPO_DIR/etc/nactopus.conf" "$ROOT/etc/nactopus.conf"
cp "$REPO_DIR/VERSION" "$ROOT/VERSION"
cat > "$ROOT/bin/curl" <<MOCK
#!/bin/sh
set +e
out=""; url=""; hdr=""; wout=""; fail=0
while [ \$# -gt 0 ]; do
  case \$1 in
    -o) out=\$2; shift 2;;
    -D) hdr=\$2; shift 2;;
    -w) wout=\$2; shift 2;;
    --max-filesize|--connect-timeout|--max-time|--proto|--proto-redir|--cacert|--max-redirs|--retry|--retry-delay|--retry-max-time|--user-agent) shift 2;;
    https://*) url=\$1; shift;;
    -*f*) fail=1; shift;;
    *) shift;;
  esac
done
[ -n "\$out" ] && [ -n "\$url" ] || exit 1
rel=\${url#https://mock.local/}
status=404
if [ -f "$FIX/\$rel" ]; then status=200; fi
[ -n "\$hdr" ] && printf 'HTTP/1.1 %s X\r\n\r\n' "\$status" > "\$hdr"
[ -n "\$wout" ] && printf '%s' "\$status"
if [ "\$status" = 200 ]; then cp "$FIX/\$rel" "\$out"; exit 0; fi
[ "\$fail" = 1 ] && exit 22
exit 0
MOCK
chmod +x "$ROOT/bin/curl"
export FIX
export NACTOPUS_ROOT="$ROOT" NACTOPUS_RUN="$RUN" NACTOPUS_FIRMWARE="44.07.33.32" \
    NACTOPUS_HARDWARE="vp2" NACTOPUS_WAVE="Wave 4" \
    NACTOPUS_INDEX_URL="https://mock.local/index.json" \
    NACTOPUS_SELF_UPDATE_URL="https://mock.local/nactopus-release.json" \
    NACTOPUS_BOOT_UPDATE_CHECK=0 NACTOPUS_NO_REEXEC=1
pkg() { sh "$PKG_SCRIPT" "$@"; }
sha256_of() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi; }
build_pkg() {
    _id=$1 _ver=$2 _extra=${3:-'{}'} _body=${4:-'exit 0'}
    _st="$TEST_TMP/stage-$_id-$_ver"; rm -rf "$_st"; mkdir -p "$_st/payload"
    printf 'PNG-%s-%s\n' "$_id" "$_ver" > "$_st/payload/icon.png"
    _list="$TEST_TMP/pl.$$"; : > "$_list"
    (cd "$_st" && find payload -type f -print | sed 's|^\./||' | LC_ALL=C sort) | while IFS= read -r _f; do
        printf '%s  %s\n' "$(sha256_of "$_st/$_f")" "$_f" >> "$_list"
    done
    _pl=$(sha256_of "$_list"); rm -f "$_list"
    jq -n --arg id "$_id" --arg ver "$_ver" --arg sha "$_pl" --argjson ex "$_extra" '{
        id:$id,name:$id,author:"T",description:"T",version:$ver,category:"utility",
        icon:"payload/icon.png",firmware:["44.07.33.32"],hardware:[],conflicts:[],
        sha256:$sha,requires_reboot:false,settings_schema:[]
    } + $ex' > "$_st/manifest.json"
    for _h in install enable apply disable uninstall; do printf '#!/bin/sh\nexit 0\n' > "$_st/$_h.sh"; done
    printf '#!/bin/sh\n%s\n' "$_body" > "$_st/apply.sh"
    (cd "$_st" && tar -czf "$FIX/$_id-$_ver.tar.gz" manifest.json install.sh enable.sh apply.sh disable.sh uninstall.sh payload)
    printf '%s %s' "$(sha256_of "$FIX/$_id-$_ver.tar.gz")" "$_pl"
}
read -r A_APP P_APP <<APP
$(build_pkg app 1.0.0 '{"depends":[{"id":"base","version":">=1.0.0"}]}')
APP
read -r A_BASE P_BASE <<BASE
$(build_pkg base 1.0.0 '{}')
BASE
# Package whose install.sh fails, to test transactional rollback.
ST="$TEST_TMP/stage-failpkg"; rm -rf "$ST"; mkdir -p "$ST/payload"
printf 'PNG\n' > "$ST/payload/icon.png"
LIST="$TEST_TMP/pl.$$"; : > "$LIST"
(cd "$ST" && find payload -type f -print | sed 's|^\./||' | LC_ALL=C sort) | while IFS= read -r _f; do
    printf '%s  %s\n' "$(sha256_of "$ST/$_f")" "$_f" >> "$LIST"
done
P_FAIL=$(sha256_of "$LIST"); rm -f "$LIST"
jq -n --arg sha "$P_FAIL" '{id:"failpkg",name:"failpkg",author:"T",description:"T",version:"1.0.0",category:"utility",icon:"payload/icon.png",firmware:["44.07.33.32"],hardware:[],conflicts:[],sha256:$sha,requires_reboot:false,settings_schema:[]}' > "$ST/manifest.json"
for _h in enable apply disable uninstall; do printf '#!/bin/sh\nexit 0\n' > "$ST/$_h.sh"; done
printf '#!/bin/sh\nexit 1\n' > "$ST/install.sh"
(cd "$ST" && tar -czf "$FIX/failpkg-1.0.0.tar.gz" manifest.json install.sh enable.sh apply.sh disable.sh uninstall.sh payload)
A_FAIL=$(sha256_of "$FIX/failpkg-1.0.0.tar.gz")
jq -n --arg aa "$A_APP" --arg pa "$P_APP" --arg ab "$A_BASE" --arg pb "$P_BASE" --arg af "$A_FAIL" --arg pf "$P_FAIL" '{schema_version:1,
  repo:{name:"Demo"},packages:[
  {id:"app",name:"app",author:"T",description:"T",version:"1.0.0",category:"utility",icon:"payload/icon.png",
   firmware:["44.07.33.32"],hardware:[],conflicts:[],payload_sha256:$pa,requires_reboot:false,
   settings_schema:[],example:false,url:"https://mock.local/app-1.0.0.tar.gz",sha256:$aa,
   depends:[{id:"base",version:">=1.0.0"}]},
  {id:"base",name:"base",author:"T",description:"T",version:"1.0.0",category:"utility",icon:"payload/icon.png",
   firmware:["44.07.33.32"],hardware:[],conflicts:[],payload_sha256:$pb,requires_reboot:false,
   settings_schema:[],example:false,url:"https://mock.local/base-1.0.0.tar.gz",sha256:$ab},
  {id:"failpkg",name:"failpkg",author:"T",description:"T",version:"1.0.0",category:"utility",icon:"payload/icon.png",
   firmware:["44.07.33.32"],hardware:[],conflicts:[],payload_sha256:$pf,requires_reboot:false,
   settings_schema:[],example:false,url:"https://mock.local/failpkg-1.0.0.tar.gz",sha256:$af}
]}' > "$FIX/index.json"
# Signed, pinned ephemeral local feed.
mkdir -p "$ROOT/etc/keys"
openssl genrsa -out "$TEST_TMP/key.pem" 2048 2>/dev/null
openssl rsa -in "$TEST_TMP/key.pem" -pubout -out "$ROOT/etc/keys/official.pub" 2>/dev/null
openssl dgst -sha256 -sign "$TEST_TMP/key.pem" -out "$FIX/index.json.sig" "$FIX/index.json" 2>/dev/null
pkg sync >/dev/null 2>&1
# Explicit negative checks: unpinned official feed is browse-only and cannot install.
mv "$ROOT/etc/keys/official.pub" "$TEST_TMP/pin.saved"
rows_unpinned=$(pkg sources 2>/dev/null)
assert_ok '.[0].id == "official" and .[0].verified == false and .[0].browse_only == true' "$rows_unpinned" "unpinned official source row is browse-only"
unsigned_plan=$(pkg plan install app 2>/dev/null || :)
assert_ok '.ok == false and .code == "source_unverified" and (.message | contains("browse-only"))' "$unsigned_plan" "plan refuses unpinned official feed"
unsigned_legacy=$(pkg install app 2>&1 || :)
printf '%s' "$unsigned_legacy" | grep -qi 'browse-only\|unverified\|not installable' || fail_test "legacy install bypassed verification: $unsigned_legacy"
[ ! -e "$ROOT/packages/app" ] && [ ! -e "$ROOT/packages/base" ] || fail_test "unverified legacy install mutated packages"
ok "legacy install refuses unpinned official feed"
mv "$TEST_TMP/pin.saved" "$ROOT/etc/keys/official.pub"
plan=$(pkg plan install app)
assert_ok '.ok == true and .code == "ok" and (.data.plan_token | type) == "string" and (.data.steps | length) == 2 and .data.steps[0].pkg == "base"' "$plan" "plan returns token and ordered steps"
tok=$(printf '%s' "$plan" | jq -r '.data.plan_token')
applied=$(pkg apply-plan "$tok")
assert_ok '.ok == true and .data.applied == ["base","app"]' "$applied" "apply-plan applies staged graph"
[ ! -e "$ROOT/state/transaction-in-progress" ] || fail_test "transaction marker left after success"
ok "transaction marker removed after consistent state"
again=$(pkg apply-plan "$tok" 2>/dev/null || :)
assert_ok '.ok == false and .code == "invalid_token"' "$again" "plan token is single-use"
plan2=$(pkg plan enable base)
tok2=$(printf '%s' "$plan2" | jq -r '.data.plan_token')
# Drift installed state before applying.
pkg uninstall app >/dev/null
stale=$(pkg apply-plan "$tok2" 2>/dev/null || :)
assert_ok '.ok == false and .code == "stale_plan"' "$stale" "state drift returns stale_plan"
pkg uninstall base >/dev/null
# Drift/unpin between plan and apply must fail closed as stale_plan.
plan3=$(pkg plan install failpkg)
tok3=$(printf '%s' "$plan3" | jq -r '.data.plan_token')
mv "$ROOT/etc/keys/official.pub" "$TEST_TMP/pin.saved"
drifted=$(pkg apply-plan "$tok3" 2>/dev/null || :)
assert_ok '.ok == false and .code == "stale_plan"' "$drifted" "apply-plan revalidates unpinned drift as stale_plan"
[ ! -e "$ROOT/packages/failpkg" ] || fail_test "drifted unverified plan mutated packages"
[ ! -e "$ROOT/state/transaction-in-progress" ] || fail_test "drifted plan left transaction marker"
ok "drifted unverified plan left no mutation or marker"
mv "$TEST_TMP/pin.saved" "$ROOT/etc/keys/official.pub"
# Roll back an install whose install.sh fails; leave no marker or package.
plan3=$(pkg plan install failpkg)
tok3=$(printf '%s' "$plan3" | jq -r '.data.plan_token')
rolled=$(pkg apply-plan "$tok3" 2>/dev/null || :)
assert_ok '.ok == false and .code == "hook_failed" and (.message | contains("restored")) and .data.rolled_back == true' "$rolled" "failed apply rolls back and reports rollback"
[ ! -e "$ROOT/packages/failpkg" ] || fail_test "failed install left package behind"
[ ! -e "$ROOT/state/transaction-in-progress" ] || fail_test "successful rollback left transaction marker"
ok "failed apply removed package and cleared marker"
legacy=$(pkg install app 2>&1 || :)
printf '%s' "$legacy" | grep -q 'confirmation_required' || fail_test "legacy install with dependency did not require confirmation: $legacy"
ok "legacy mutation path refuses additional changes with confirmation_required"
: > "$ROOT/state/transaction-in-progress"
if pkg boot-init >/dev/null 2>&1; then fail_test "boot-init accepted pending transaction marker"; fi
[ -e "$ROOT/state/tweaks-disabled" ] || fail_test "boot-init did not enter safe mode"
ok "boot-init guards incomplete transaction with safe mode"
rm -f "$ROOT/state/transaction-in-progress" "$ROOT/state/tweaks-disabled"

printf '\nALL RESOLVER TESTS PASSED (%d assertions)\n' "$PASS"
