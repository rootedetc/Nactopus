#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RESCUE="$REPO_ROOT/system/nactopus-rescue.sh"
OVERLAY="$REPO_ROOT/system/overlay.sh"
INSTALL="$REPO_ROOT/system/install.sh"
UNINSTALL="$REPO_ROOT/system/uninstall.sh"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

PASS=0
FAIL=0

pass() {
    PASS=$((PASS + 1))
    printf 'PASS: %s\n' "$1"
}

fail() {
    FAIL=$((FAIL + 1))
    printf 'FAIL: %s\n' "$1" >&2
}

assert_eq() {
    local actual="$1" expected="$2" msg="$3"
    if [ "$actual" = "$expected" ]; then
        pass "$msg"
    else
        fail "$msg (got '$actual', expected '$expected')"
    fi
}

assert_file() {
    local path="$1" msg="$2"
    if [ -e "$path" ]; then
        pass "$msg"
    else
        fail "$msg (missing $path)"
    fi
}

assert_no_file() {
    local path="$1" msg="$2"
    if [ ! -e "$path" ]; then
        pass "$msg"
    else
        fail "$msg (unexpected $path)"
    fi
}

assert_contains() {
    local haystack="$1" needle="$2" msg="$3"
    if printf '%s\n' "$haystack" | grep -qF -- "$needle"; then
        pass "$msg"
    else
        fail "$msg (missing '$needle' in '$haystack')"
    fi
}

# Helper for md5sum portability (Linux md5sum vs macOS md5 -r)
md5_hex() {
    if command -v md5sum >/dev/null 2>&1; then
        md5sum < "$1" | cut -c1-32
    else
        md5 -q "$1"
    fi
}

STUB_BIN="$TMP/bin"
mkdir -p "$STUB_BIN"

# Portable md5sum stub if needed
if ! command -v md5sum >/dev/null 2>&1; then
    cat > "$STUB_BIN/md5sum" <<'EOF'
#!/bin/sh
if [ "$#" -eq 0 ]; then
    md5 -q | awk '{print $1 "  -"}'
else
    for f in "$@"; do
        echo "$(md5 -q "$f")  $f"
    done
fi
EOF
    chmod +x "$STUB_BIN/md5sum"
fi

# ---------------------------------------------------------------------------
# 1. Rescue: failed-boot counts, overlay-disabled, tweaks-disabled, boot-id
# ---------------------------------------------------------------------------
R1="$TMP/rescue1"
P1="$TMP/proc1"
mkdir -p "$R1/opt/nactopus/state" "$R1/run/nactopus" "$R1/var/lib/systemd" "$P1/sys/kernel/random"
echo "123e4567-e89b-12d3-a456-426614174000" > "$P1/sys/kernel/random/boot_id"
echo "console=ttymxc0 run_rsn=1" > "$P1/cmdline"
echo "100.00 50.00" > "$P1/uptime"

# 1st failed boot
NACTOPUS_ROOT="$R1" NACTOPUS_PROC="$P1" PATH="$STUB_BIN:$PATH" "$RESCUE" start
assert_eq "$(cat "$R1/opt/nactopus/state/boot-count")" "1" "1st boot sets boot-count=1"
assert_eq "$(cat "$R1/run/nactopus/boot-id")" "123e4567-e89b-12d3-a456-426614174000" "boot-id written from proc"
assert_no_file "$R1/opt/nactopus/state/overlay-disabled" "1st boot does not disable overlay"
assert_no_file "$R1/opt/nactopus/state/tweaks-disabled" "1st boot does not disable tweaks"

packages="$R1/opt/nactopus/packages"
mkdir -p "$packages/same" "$packages/old"
cp "$R1/run/nactopus/boot-id" "$packages/same/REBOOT_PENDING"
echo previous > "$packages/old/REBOOT_PENDING"
touch "$packages/same/DISABLED" "$packages/old/DISABLED"
NACTOPUS_ROOT="$R1/opt/nactopus" NACTOPUS_RUN="$R1/tmp/nactopus" \
    NACTOPUS_BOOT_ID_FILE="$R1/run/nactopus/boot-id" \
    sh "$REPO_ROOT/daemon/nactopus-pkg.sh" boot-init >/dev/null
assert_file "$packages/same/REBOOT_PENDING" "boot-init retains rescue's current boot ID"
assert_no_file "$packages/old/REBOOT_PENDING" "boot-init clears a previous boot ID"

# Idempotency guard: second start in same boot does nothing
NACTOPUS_ROOT="$R1" NACTOPUS_PROC="$P1" PATH="$STUB_BIN:$PATH" "$RESCUE" start
assert_eq "$(cat "$R1/opt/nactopus/state/boot-count")" "1" "start is idempotent within same boot"

# 2nd failed boot
rm -f "$R1/run/nactopus/boot-counted"
NACTOPUS_ROOT="$R1" NACTOPUS_PROC="$P1" PATH="$STUB_BIN:$PATH" "$RESCUE" start
assert_eq "$(cat "$R1/opt/nactopus/state/boot-count")" "2" "2nd boot sets boot-count=2"
assert_no_file "$R1/opt/nactopus/state/overlay-disabled" "2nd boot does not yet disable overlay"

# 3rd failed boot (n=2 -> overlay-disabled)
rm -f "$R1/run/nactopus/boot-counted"
NACTOPUS_ROOT="$R1" NACTOPUS_PROC="$P1" PATH="$STUB_BIN:$PATH" "$RESCUE" start
assert_eq "$(cat "$R1/opt/nactopus/state/boot-count")" "3" "3rd boot sets boot-count=3"
assert_file "$R1/opt/nactopus/state/overlay-disabled" "3rd boot disables overlay"
assert_no_file "$R1/opt/nactopus/state/tweaks-disabled" "3rd boot does not yet disable tweaks"

# 4th failed boot (n=3 -> tweaks-disabled)
rm -f "$R1/run/nactopus/boot-counted"
NACTOPUS_ROOT="$R1" NACTOPUS_PROC="$P1" PATH="$STUB_BIN:$PATH" "$RESCUE" start
assert_eq "$(cat "$R1/opt/nactopus/state/boot-count")" "4" "4th boot sets boot-count=4"
assert_file "$R1/opt/nactopus/state/tweaks-disabled" "4th boot disables tweaks"

# status prints all 5 fields
st="$(NACTOPUS_ROOT="$R1" NACTOPUS_PROC="$P1" PATH="$STUB_BIN:$PATH" "$RESCUE" status)"
assert_contains "$st" "boot-count: 4" "status shows boot-count"
assert_contains "$st" "overlay-disabled: yes" "status shows overlay-disabled"
assert_contains "$st" "tweaks-disabled: yes" "status shows tweaks-disabled"
assert_contains "$st" "boot-counted: yes" "status shows boot-counted"
assert_contains "$st" "clean-shutdown: no" "status shows clean-shutdown"

# reset clears all markers and resets boot-count
NACTOPUS_ROOT="$R1" NACTOPUS_PROC="$P1" PATH="$STUB_BIN:$PATH" "$RESCUE" reset
assert_eq "$(cat "$R1/opt/nactopus/state/boot-count")" "0" "reset sets boot-count=0"
assert_no_file "$R1/opt/nactopus/state/overlay-disabled" "reset removes overlay-disabled"
assert_no_file "$R1/opt/nactopus/state/tweaks-disabled" "reset removes tweaks-disabled"
assert_no_file "$R1/opt/nactopus/state/clean-shutdown" "reset removes clean-shutdown"
assert_no_file "$R1/opt/nactopus/state/last-recovers" "reset removes last-recovers"

# ---------------------------------------------------------------------------
# 2. Rescue: 10 clean short shutdowns never trip rescue
# ---------------------------------------------------------------------------
R2="$TMP/rescue2"
P2="$TMP/proc2"
mkdir -p "$R2/opt/nactopus/state" "$R2/run/nactopus" "$R2/var/lib/systemd" "$P2"
echo "console=ttymxc0 run_rsn=1" > "$P2/cmdline"
: > "$R2/var/lib/systemd/system_status.txt"

for i in 1 2 3 4 5 6 7 8 9 10; do
    rm -f "$R2/run/nactopus/boot-counted"
    if [ "$i" -gt 1 ]; then
        echo clean > "$R2/opt/nactopus/state/clean-shutdown"
    fi
    NACTOPUS_ROOT="$R2" NACTOPUS_PROC="$P2" PATH="$STUB_BIN:$PATH" "$RESCUE" start
done
assert_eq "$(cat "$R2/opt/nactopus/state/boot-count")" "1" "10 clean short shutdowns keep boot-count=1"
assert_no_file "$R2/opt/nactopus/state/overlay-disabled" "10 clean short shutdowns do not disable overlay"
assert_no_file "$R2/opt/nactopus/state/tweaks-disabled" "10 clean short shutdowns do not disable tweaks"

# ---------------------------------------------------------------------------
# 3. Rescue: run_rsn=12 and run_rsn=13 with clean-shutdown still count as failed
# ---------------------------------------------------------------------------
echo clean > "$R2/opt/nactopus/state/clean-shutdown"
rm -f "$R2/run/nactopus/boot-counted"
echo "console=ttymxc0 run_rsn=12" > "$P2/cmdline"
NACTOPUS_ROOT="$R2" NACTOPUS_PROC="$P2" PATH="$STUB_BIN:$PATH" "$RESCUE" start
assert_eq "$(cat "$R2/opt/nactopus/state/boot-count")" "2" "run_rsn=12 counts as failed despite clean-shutdown"

echo clean > "$R2/opt/nactopus/state/clean-shutdown"
rm -f "$R2/run/nactopus/boot-counted"
echo "console=ttymxc0 run_rsn=13" > "$P2/cmdline"
NACTOPUS_ROOT="$R2" NACTOPUS_PROC="$P2" PATH="$STUB_BIN:$PATH" "$RESCUE" start
assert_eq "$(cat "$R2/opt/nactopus/state/boot-count")" "3" "run_rsn=13 counts as failed despite clean-shutdown"
assert_file "$R2/opt/nactopus/state/overlay-disabled" "run_rsn=12/13 push boot-count to trip overlay-disabled"

# ---------------------------------------------------------------------------
for reason in 10 11; do
    echo clean > "$R2/opt/nactopus/state/clean-shutdown"
    rm -f "$R2/run/nactopus/boot-counted"
    echo "run_rsn=$reason" > "$P2/cmdline"
    NACTOPUS_ROOT="$R2" NACTOPUS_PROC="$P2" "$RESCUE" start
    assert_eq "$(cat "$R2/opt/nactopus/state/boot-count")" "$((reason - 6))" "run_rsn=$reason counts as failed despite clean-shutdown"
done

# 4. Rescue: new critical RECOVER: line with clean-shutdown still counts as failed
# ---------------------------------------------------------------------------
R3="$TMP/rescue3"
P3="$TMP/proc3"
mkdir -p "$R3/opt/nactopus/state" "$R3/run/nactopus" "$R3/var/lib/systemd" "$P3"
echo "console=ttymxc0 run_rsn=1" > "$P3/cmdline"
: > "$R3/var/lib/systemd/system_status.txt"
NACTOPUS_ROOT="$R3" NACTOPUS_PROC="$P3" PATH="$STUB_BIN:$PATH" "$RESCUE" start
echo clean > "$R3/opt/nactopus/state/clean-shutdown"
rm -f "$R3/run/nactopus/boot-counted"
echo "2026-12-28 RECOVER: wayland" >> "$R3/var/lib/systemd/system_status.txt"
NACTOPUS_ROOT="$R3" NACTOPUS_PROC="$P3" PATH="$STUB_BIN:$PATH" "$RESCUE" start
assert_eq "$(cat "$R3/opt/nactopus/state/boot-count")" "2" "new critical RECOVER line counts as failed"

# ---------------------------------------------------------------------------
# 5. Rescue: watch confirms boot when uptime >= GOOD, runup flag exists, PIDs stable
#            and writes clean-shutdown on TERM
# ---------------------------------------------------------------------------
R4="$TMP/rescue4"
P4="$TMP/proc4"
WBIN="$TMP/wbin"
mkdir -p "$R4/opt/nactopus/state" "$R4/run/nactopus" "$R4/tmp" "$P4" "$WBIN"
echo "100.00 50.00" > "$P4/uptime"
: > "$R4/tmp/uifwk.internalapp.runup_complete"
: > "$R4/run/nactopus/boot-counted"
echo "1" > "$R4/opt/nactopus/state/boot-count"
cat > "$WBIN/pidof" <<'EOF'
#!/bin/sh
echo "1234"
EOF
chmod +x "$WBIN/pidof"

NACTOPUS_ROOT="$R4" NACTOPUS_PROC="$P4" NACTOPUS_GOOD_SECONDS=10 NACTOPUS_STABLE_SECONDS=0 NACTOPUS_WATCH_SLEEP=1 \
    PATH="$WBIN:$STUB_BIN:$PATH" "$RESCUE" watch
assert_eq "$(cat "$R4/opt/nactopus/state/boot-count")" "0" "watch confirms boot and resets boot-count to 0"

# Test TERM writes clean-shutdown
echo "1" > "$R4/opt/nactopus/state/boot-count"
rm -f "$R4/tmp/uifwk.internalapp.runup_complete" "$R4/opt/nactopus/state/clean-shutdown"
NACTOPUS_ROOT="$R4" NACTOPUS_PROC="$P4" NACTOPUS_GOOD_SECONDS=10 NACTOPUS_STABLE_SECONDS=5 NACTOPUS_WATCH_SLEEP=5 \
    PATH="$WBIN:$STUB_BIN:$PATH" "$RESCUE" watch &
WPID=$!
sleep 1
kill -TERM "$WPID" 2>/dev/null || true
wait "$WPID" 2>/dev/null || true
assert_file "$R4/opt/nactopus/state/clean-shutdown" "watch writes clean-shutdown on TERM"

# ---------------------------------------------------------------------------
# 6. Overlay: mount, checksum mismatch, reverse-order unmount, partial unwind,
#             writable /tmp/nactopus/broken
# ---------------------------------------------------------------------------
O1="$TMP/overlay1"
OBIN="$TMP/obin"
OLOG="$TMP/overlay.log"
mkdir -p "$O1/opt/nactopus/pages" "$O1/opt/nactopus/state" "$O1/run/nactopus" \
    "$O1/mnt/mmc_ovip/media/datastore/ui/HMIApplications/a" \
    "$O1/mnt/mmc_ovip/media/datastore/ui/HMIApplications/b" \
    "$OBIN"
: > "$O1/run/nactopus/boot-counted"
: > "$OLOG"

printf 'stock-a\n' > "$O1/mnt/mmc_ovip/media/datastore/ui/HMIApplications/a/file1.qml"
printf 'stock-b\n' > "$O1/mnt/mmc_ovip/media/datastore/ui/HMIApplications/b/file2.qml"
printf 'new-a\n' > "$O1/opt/nactopus/pages/page1.qml"
printf 'new-b\n' > "$O1/opt/nactopus/pages/page2.qml"

SA=$(md5_hex "$O1/mnt/mmc_ovip/media/datastore/ui/HMIApplications/a/file1.qml")
SB=$(md5_hex "$O1/mnt/mmc_ovip/media/datastore/ui/HMIApplications/b/file2.qml")
CA=$(md5_hex "$O1/opt/nactopus/pages/page1.qml")
CB=$(md5_hex "$O1/opt/nactopus/pages/page2.qml")

cat > "$O1/opt/nactopus/pages/pages.txt" <<EOF
$SA $CA a/file1.qml page1.qml InternetApplication internet.service
$SB $CB b/file2.qml page2.qml InternetApplication internet.service
EOF

cat > "$OBIN/mount" <<EOF
#!/bin/sh
echo "mount \$*" >> "$OLOG"
if [ "\$1" = "-o" ] && [ "\$2" = "bind" ]; then
    cp "\$3" "\$4"
    exit 0
fi
exit 1
EOF
cat > "$OBIN/umount" <<EOF
#!/bin/sh
echo "umount \$1" >> "$OLOG"
case "\$1" in
    */a/file1.qml) printf 'stock-a\n' > "\$1" ;;
    */b/file2.qml) printf 'stock-b\n' > "\$1" ;;
esac
exit 0
EOF
chmod +x "$OBIN/mount" "$OBIN/umount"

NACTOPUS_ROOT="$O1" PATH="$OBIN:$STUB_BIN:$PATH" "$OVERLAY" start
assert_file "$O1/tmp/nactopus/broken" "overlay start creates /tmp/nactopus/broken"
assert_eq "$(cat "$O1/mnt/mmc_ovip/media/datastore/ui/HMIApplications/a/file1.qml")" "new-a" "overlay bind-mounts file1.qml"
assert_eq "$(cat "$O1/mnt/mmc_ovip/media/datastore/ui/HMIApplications/b/file2.qml")" "new-b" "overlay bind-mounts file2.qml"

: > "$OLOG"
NACTOPUS_ROOT="$O1" PATH="$OBIN:$STUB_BIN:$PATH" "$OVERLAY" stop
UMOUNT_LINES="$(cat "$OLOG")"
FIRST_UMOUNT="$(printf '%s\n' "$UMOUNT_LINES" | sed -n '1p')"
SECOND_UMOUNT="$(printf '%s\n' "$UMOUNT_LINES" | sed -n '2p')"
assert_contains "$FIRST_UMOUNT" "b/file2.qml" "overlay stop unmounts b/file2.qml first (reverse order)"
assert_contains "$SECOND_UMOUNT" "a/file1.qml" "overlay stop unmounts a/file1.qml second (reverse order)"
assert_no_file "$O1/run/nactopus/mounts" "overlay stop removes mounts ledger"

mkdir -p "$O1/proc" "$O1/var/lib/systemd"
: > "$O1/proc/mounts"
overlay() {
    NACTOPUS_ROOT="$O1" NACTOPUS_PROC="$O1/proc" NACTOPUS_GUARD_SLEEP=0 \
        PATH="$OBIN:$STUB_BIN:$PATH" "$OVERLAY" "$@"
}
state="$O1/opt/nactopus/state"
ledger="$O1/run/nactopus/mounts"
touch "$state/overlay-disabled"
overlay start
assert_no_file "$ledger" "disabled overlay skips mounting"
rm "$state/overlay-disabled" "$O1/run/nactopus/boot-counted"
if overlay start 2>/dev/null; then fail "uncounted boot"; else pass "overlay rejects uncounted boot"; fi
touch "$O1/run/nactopus/boot-counted"
rm "$O1/tmp/nactopus/broken"
ln -s "$OLOG" "$O1/tmp/nactopus/broken"
if overlay start; then fail "marker symlink"; else pass "overlay rejects marker symlink"; fi
rm "$O1/tmp/nactopus/broken"
overlay start
echo error > "$O1/tmp/nactopus/broken"
overlay guard
assert_eq "$(cat "$state/overlay-disabled")" guard:broken "broken QML disables overlay"
assert_no_file "$ledger" "broken QML uncovers stock pages"
rm "$state/overlay-disabled" "$O1/tmp/nactopus/broken"
cat > "$OBIN/pidof" <<'EOF'
#!/bin/sh
[ "$1" = InternetApplication ] || exit 1
if [ ! -e "$NACTOPUS_ROOT/seen" ]; then
    touch "$NACTOPUS_ROOT/seen"
    echo 123
else
    echo 'RECOVER: ovip-sys-conn-internet-app' >> "$NACTOPUS_ROOT/var/lib/systemd/system_status.txt"
    exit 1
fi
EOF
cat > "$OBIN/sleep" <<'EOF'
#!/bin/sh
# Bound the test even if the guard misses the disappearance.
[ ! -e "$NACTOPUS_ROOT/tick" ] || kill -TERM "$PPID"
touch "$NACTOPUS_ROOT/tick"
EOF
chmod +x "$OBIN/pidof" "$OBIN/sleep"
for crash in 1 2; do
    rm -f "$O1/seen" "$O1/tick"
    overlay start
    overlay guard
    assert_no_file "$ledger" "crash $crash uncovers stock pages"
    assert_eq "$(cat "$state/guard-crashes")" "$crash" "guard counts crash $crash"
    if [ "$crash" = 1 ]; then assert_no_file "$state/overlay-disabled" "first crash permits retry"; fi
done
assert_eq "$(cat "$state/overlay-disabled")" guard:crash "second crash disables overlay"
NACTOPUS_ROOT="$O1" "$RESCUE" reset
assert_no_file "$state/guard-crashes" "reset clears guard crashes"
overlay start
target="$O1/mnt/mmc_ovip/media/datastore/ui/HMIApplications/a/file1.qml"
echo changed > "$target"
echo "dev $target ext4 rw 0 0" > "$O1/proc/mounts"
if overlay stop 2>/dev/null; then fail "unverified mount"; else pass "stop rejects unverified active mount"; fi
assert_file "$ledger" "unresolved mount retains ledger"
: > "$O1/proc/mounts"
overlay stop

# Stock checksum mismatch rejection
printf 'tampered\n' > "$O1/mnt/mmc_ovip/media/datastore/ui/HMIApplications/a/file1.qml"
if overlay start 2>/dev/null; then
    fail "overlay start rejects stock checksum mismatch"
else
    pass "overlay start rejects stock checksum mismatch"
fi
printf 'stock-a\n' > "$O1/mnt/mmc_ovip/media/datastore/ui/HMIApplications/a/file1.qml"

# Partial-mount failure unwind (fail on 2nd mount)
cat > "$OBIN/mount" <<EOF
#!/bin/sh
echo "mount \$*" >> "$OLOG"
if [ "\$1" = "-o" ] && [ "\$2" = "bind" ]; then
    case "\$4" in
        */b/file2.qml) exit 1 ;;
    esac
    cp "\$3" "\$4"
    exit 0
fi
exit 1
EOF
chmod +x "$OBIN/mount"
: > "$OLOG"
if overlay start 2>/dev/null; then
    fail "overlay start fails when second mount fails"
else
    pass "overlay start fails when second mount fails"
fi
assert_contains "$(cat "$OLOG")" "umount $O1/mnt/mmc_ovip/media/datastore/ui/HMIApplications/a/file1.qml" \
    "partial-mount failure unwinds first mount"
assert_no_file "$O1/run/nactopus/mounts" "partial-mount failure cleans up mounts ledger"

# ---------------------------------------------------------------------------
# 7. Install & Uninstall (test mode, version file + os-release, bundle files)
# ---------------------------------------------------------------------------
PKG="$TMP/pkg"
mkdir -p "$PKG/system/systemd" "$PKG/pages" "$PKG/ui" "$PKG/daemon" "$PKG/etc" "$PKG/bin" "$PKG/repo"
cp "$REPO_ROOT/system/"*.sh "$PKG/system/"
cp "$REPO_ROOT/system/systemd/"*.service "$PKG/system/systemd/"
printf 'dummy\n' > "$PKG/pages/pages.txt"
printf 'import QtQuick 2.0\n' > "$PKG/ui/NactopusApp.qml"
printf '#!/bin/sh\n' > "$PKG/daemon/nactopusd.sh"
printf '#!/bin/sh\n' > "$PKG/daemon/nactopus-pkg.sh"
printf '#!/bin/sh\n' > "$PKG/daemon/sources.sh"
printf '.packages[]\n' > "$PKG/daemon/resolve.jq"
mkdir -p "$PKG/etc/keys"
printf -- '-----BEGIN PUBLIC KEY-----\nTEST\n-----END PUBLIC KEY-----\n' > "$PKG/etc/keys/official.pub"
printf 'NACTOPUS_TEST=1\n' > "$PKG/etc/nactopus.conf"
printf 'CERT\n' > "$PKG/etc/ca-bundle.crt"
printf '#!/bin/sh\n' > "$PKG/bin/curl"
printf '#!/bin/sh\n' > "$PKG/bin/jq"
cp "$REPO_ROOT/VERSION" "$PKG/VERSION"
cp "$REPO_ROOT/etc/sources.json" "$PKG/etc/sources.json"
cp "$REPO_ROOT/repo/index.json" "$PKG/repo/index.json"

# Stub systemctl and md5sum (returning stock hash for INTERNET_0006SkinLogic.qml)
SC_LOG="$TMP/systemctl.log"
: > "$SC_LOG"
cat > "$STUB_BIN/systemctl" <<EOF
#!/bin/sh
echo "systemctl \$*" >> "$SC_LOG"
exit 0
EOF
chmod +x "$STUB_BIN/systemctl"

# Case A: etc/nactopus-firmware-version
I1="$TMP/inst1"
mkdir -p "$I1/etc" "$I1/mnt/mmc_ovip/media/datastore/ui/HMIApplications/Conn/Internet/qml/InternetHMILib"
printf '44.07.33.32' > "$I1/etc/nactopus-firmware-version"
printf 'stock\n' > "$I1/mnt/mmc_ovip/media/datastore/ui/HMIApplications/Conn/Internet/qml/InternetHMILib/INTERNET_0006SkinLogic.qml"

# Create md5sum stub that returns the expected stock hash for this test only
MD5_STOCK_BIN="$TMP/md5stock"
mkdir -p "$MD5_STOCK_BIN"
cat > "$MD5_STOCK_BIN/md5sum" <<'EOF'
#!/bin/sh
echo "0a06510926c00a3d4c36e57f58a03e47  -"
EOF
chmod +x "$MD5_STOCK_BIN/md5sum"

mv "$I1/etc/nactopus-firmware-version" "$I1/version"
echo 'BUILD_ID=44.07.33.329' > "$I1/etc/os-release"
if NACTOPUS_ROOT="$I1" NACTOPUS_TEST_MODE=1 PATH="$MD5_STOCK_BIN:$STUB_BIN:$PATH" "$PKG/system/install.sh" --no-reboot 2>/dev/null; then
    fail "wrong firmware"
else
    pass "install rejects similar firmware prefix"
fi
mv "$I1/version" "$I1/etc/nactopus-firmware-version"
if NACTOPUS_ROOT="$I1" NACTOPUS_TEST_MODE=1 PATH="$STUB_BIN:$PATH" "$PKG/system/install.sh" --no-reboot 2>/dev/null; then
    fail "wrong stock MD5"
else
    pass "install rejects wrong stock MD5"
fi
assert_no_file "$I1/opt/nactopus" "preflight failures leave destination absent"
wants="$I1/etc/systemd/system/oip-cpi-mandatory.target.wants"

NACTOPUS_ROOT="$I1" NACTOPUS_TEST_MODE=1 NACTOPUS_SYSTEMCTL="$STUB_BIN/systemctl" \
    PATH="$MD5_STOCK_BIN:$STUB_BIN:$PATH" "$PKG/system/install.sh" --no-reboot
assert_file "$I1/opt/nactopus/etc/nactopus.conf" "install copies etc/nactopus.conf"
assert_file "$I1/opt/nactopus/etc/ca-bundle.crt" "install copies etc/ca-bundle.crt"
assert_file "$I1/opt/nactopus/bin/curl" "install copies bin/curl"
assert_file "$I1/opt/nactopus/bin/jq" "install copies bin/jq"
assert_eq "$(cat "$I1/opt/nactopus/etc/sources.json")" "$(cat "$PKG/etc/sources.json")" "install copies etc/sources.json"
assert_no_file "$I1/opt/nactopus/backups" "install does not create backups directory"
assert_no_file "$I1/opt/nactopus/cache" "install does not create cache directory"
assert_no_file "$I1/opt/nactopus/cache/sources/official.json" "install does not seed official source cache on NAND"
assert_no_file "$I1/opt/nactopus/cache/index.json" "install does not copy repo/index.json to NAND"
assert_eq "$(cat "$I1/opt/nactopus/daemon/sources.sh")" "$(cat "$PKG/daemon/sources.sh")" "install copies daemon/sources.sh"
assert_eq "$(cat "$I1/opt/nactopus/daemon/resolve.jq")" "$(cat "$PKG/daemon/resolve.jq")" "install copies daemon/resolve.jq"
assert_eq "$(cat "$I1/opt/nactopus/etc/keys/official.pub")" "$(cat "$PKG/etc/keys/official.pub")" "install ships etc/keys public pin"
assert_file "$I1/opt/nactopus/VERSION" "install copies VERSION"
assert_eq "$(cat "$I1/opt/nactopus/VERSION")" "$(cat "$REPO_ROOT/VERSION")" "install writes VERSION content"
version_mode="$(stat -c '%a' "$I1/opt/nactopus/VERSION" 2>/dev/null || stat -f '%Lp' "$I1/opt/nactopus/VERSION")"
assert_eq "$version_mode" "644" "install sets VERSION mode 0644"
assert_eq "$(cat "$I1/opt/nactopus/wave")" "Wave 4" "install writes Wave 4"
for u in nactopus-rescue nactopus-rescue-watch nactopus-overlay nactopus-guard nactopusd; do
    assert_eq "$(readlink "$wants/$u.service")" "/etc/systemd/system/$u.service" "install activates $u.service"
    assert_file "$I1/etc/systemd/system/$u.service" "install deploys $u.service"
done

# The full installer is the explicit reinstall path, never an in-place updater.
mkdir -p "$I1/opt/nactopus/packages/upgrade_sentinel" "$I1/opt/nactopus/config"
printf 'package sentinel\n' > "$I1/opt/nactopus/packages/upgrade_sentinel/manifest.json"
touch "$I1/opt/nactopus/packages/upgrade_sentinel/DISABLED"
printf 'configuration sentinel\n' > "$I1/opt/nactopus/config/upgrade_sentinel.json"
if NACTOPUS_ROOT="$I1" NACTOPUS_TEST_MODE=1 NACTOPUS_SYSTEMCTL="$STUB_BIN/systemctl" \
    PATH="$MD5_STOCK_BIN:$STUB_BIN:$PATH" "$PKG/system/install.sh" --no-reboot \
    >"$TMP/reinstall.out" 2>"$TMP/reinstall.err"; then
    fail "full installer overwrote an existing installation"
else
    pass "full installer refuses an existing destination before making changes"
fi
grep -q 'Back up packages/configuration' "$TMP/reinstall.err" ||
    fail "existing-destination refusal does not explain the backup/reinstall requirement"
assert_eq "$(cat "$I1/opt/nactopus/packages/upgrade_sentinel/manifest.json")" "package sentinel" \
    "existing-destination refusal preserves packages"
assert_eq "$(cat "$I1/opt/nactopus/config/upgrade_sentinel.json")" "configuration sentinel" \
    "existing-destination refusal preserves configuration"
assert_eq "$(cat "$I1/opt/nactopus/VERSION")" "$(cat "$REPO_ROOT/VERSION")" \
    "existing-destination refusal preserves VERSION"

mkdir -p "$I1/run/nactopus" "$I1/proc" "$I1/opt/nactopus/packages/on" "$I1/opt/nactopus/packages/off"
touch "$I1/opt/nactopus/packages/off/DISABLED"
mkdir -p "$I1/opt/nactopus/packages/base"
echo '{"id":"on","depends":[{"id":"base"}]}' > "$I1/opt/nactopus/packages/on/manifest.json"
echo '{"id":"base"}' > "$I1/opt/nactopus/packages/base/manifest.json"
printf '#!/bin/sh\nexec jq "$@"\n' > "$I1/opt/nactopus/bin/jq"
echo 'echo "$@" >> "$NACTOPUS_ROOT/../../disable.log"' >> "$I1/opt/nactopus/daemon/nactopus-pkg.sh"
echo a.qml > "$I1/run/nactopus/mounts"
echo "dev $I1/mnt/mmc_ovip/media/datastore/ui/HMIApplications/a.qml ext4 rw 0 0" > "$I1/proc/mounts"
if NACTOPUS_ROOT="$I1" NACTOPUS_TEST_MODE=1 NACTOPUS_PROC="$I1/proc" \
    PATH="$STUB_BIN:$PATH" "$PKG/system/uninstall.sh" --no-reboot 2>/dev/null; then
    fail "uninstall proceeded with unresolved mount"
else
    pass "uninstall aborts with unresolved mount"
fi
assert_file "$I1/opt/nactopus/system/overlay.sh" "failed uninstall preserves rollback script"
assert_file "$I1/etc/systemd/system/nactopus-guard.service" "failed uninstall preserves guard"
: > "$I1/proc/mounts"
NACTOPUS_PROC="$I1/proc" NACTOPUS_ROOT="$I1" NACTOPUS_TEST_MODE=1 NACTOPUS_SYSTEMCTL="$STUB_BIN/systemctl" \
    PATH="$MD5_STOCK_BIN:$STUB_BIN:$PATH" "$PKG/system/uninstall.sh" --no-reboot
assert_eq "$(cat "$I1/disable.log")" "disable on
disable base" "uninstall disables dependents first"
assert_no_file "$I1/opt/nactopus" "uninstall removes /opt/nactopus"
for u in nactopus-rescue nactopus-rescue-watch nactopus-overlay nactopus-guard nactopusd; do
    if [ -L "$wants/$u.service" ] || [ -e "$wants/$u.service" ]; then fail "lingering $u link"; else pass "uninstall removes $u link"; fi
    assert_no_file "$I1/etc/systemd/system/$u.service" "uninstall removes $u.service"
done

# Case B: etc/os-release BUILD_ID="44.07.33.32_NAC-r0"
I2="$TMP/inst2"
mkdir -p "$I2/etc" "$I2/mnt/mmc_ovip/media/datastore/ui/HMIApplications/Conn/Internet/qml/InternetHMILib"
printf 'BUILD_ID="44.07.33.32_NAC-r0"\n' > "$I2/etc/os-release"
printf 'stock\n' > "$I2/mnt/mmc_ovip/media/datastore/ui/HMIApplications/Conn/Internet/qml/InternetHMILib/INTERNET_0006SkinLogic.qml"

NACTOPUS_ROOT="$I2" NACTOPUS_TEST_MODE=1 NACTOPUS_SYSTEMCTL="$STUB_BIN/systemctl" \
    PATH="$MD5_STOCK_BIN:$STUB_BIN:$PATH" "$PKG/system/install.sh" --no-reboot
assert_file "$I2/opt/nactopus/firmware" "install accepts os-release BUILD_ID 44.07.33.32_NAC-r0"

# ---------------------------------------------------------------------------
# 8. BusyBox shell compatibility: find_cmd without command builtin
# ---------------------------------------------------------------------------
if grep -n 'command -v' "$REPO_ROOT/daemon/"*.sh "$REPO_ROOT/system/"*.sh >/dev/null 2>&1; then
    fail "runtime daemon/system scripts still reference command -v"
else
    pass "runtime daemon/system scripts contain zero command -v references"
fi

FCBIN="$TMP/fcbin"
FCLOCAL="$TMP/localbin"
FCSPACE="$TMP/my bin"
mkdir -p "$FCBIN" "$FCLOCAL" "$FCSPACE"
printf '#!/bin/sh\nexit 0\n' > "$FCBIN/fctool"
printf '#!/bin/sh\nexit 0\n' > "$FCLOCAL/localonly"
printf '#!/bin/sh\nexit 0\n' > "$FCSPACE/fctool"
printf '#!/bin/sh\nexit 0\n' > "$FCBIN/notexec"
chmod +x "$FCBIN/fctool" "$FCLOCAL/localonly" "$FCSPACE/fctool"
chmod 644 "$FCBIN/notexec"

{
    sed -n '/^find_cmd() {/,/^}/p' "$OVERLAY"
    sed -n '/^has_cmd() {/,/^}/p' "$OVERLAY"
    cat <<'EOF'
set -eu
_fc_tmp=$1
command() {
    printf 'find_cmd invoked the command builtin\n' >&2
    return 127
}
PATH="$_fc_tmp/fcbin:/usr/bin:/bin"; export PATH
[ "$(find_cmd fctool)" = "$_fc_tmp/fcbin/fctool" ] || exit 1
has_cmd fctool || exit 1
if find_cmd missing_tool >/dev/null 2>&1; then exit 1; fi
if has_cmd missing_tool; then exit 1; fi
if find_cmd notexec >/dev/null 2>&1; then exit 1; fi
[ "$(find_cmd "$_fc_tmp/fcbin/fctool")" = "$_fc_tmp/fcbin/fctool" ] || exit 1
if find_cmd "$_fc_tmp/fcbin/notexec" >/dev/null 2>&1; then exit 1; fi
cd "$_fc_tmp/localbin"
PATH=:/usr/bin:/usr/local/bin; export PATH
[ "$(find_cmd localonly)" = "./localonly" ] || exit 1
PATH=/nonexistent:; export PATH
[ "$(find_cmd localonly)" = "./localonly" ] || exit 1
PATH=/nonexistent::/nonexistent2; export PATH
[ "$(find_cmd localonly)" = "./localonly" ] || exit 1
PATH=; export PATH
[ "$(find_cmd localonly)" = "./localonly" ] || exit 1
PATH="$_fc_tmp/my bin"; export PATH
[ "$(find_cmd fctool)" = "$_fc_tmp/my bin/fctool" ] || exit 1
PATH="$_fc_tmp/fcbin:/usr/bin:/bin"; export PATH
set +f
find_cmd fctool >/dev/null
case $- in *f*) exit 1 ;; esac
set -f
find_cmd fctool >/dev/null
case $- in *f*) ;; *) exit 1 ;; esac
if has_cmd missing_tool; then exit 1; fi
case $- in *f*) ;; *) exit 1 ;; esac
set +f
unset IFS
find_cmd fctool >/dev/null
[ "${IFS+x}" != x ] || exit 1
if has_cmd missing_tool; then exit 1; fi
[ "${IFS+x}" != x ] || exit 1
IFS=:
find_cmd fctool >/dev/null
[ "$IFS" = ':' ] || exit 1
EOF
} > "$TMP/overlay_find_cmd_driver.sh"
if sh "$TMP/overlay_find_cmd_driver.sh" "$TMP"; then
    pass "overlay find_cmd/has_cmd work without command builtin"
else
    fail "overlay find_cmd/has_cmd failed without command builtin"
fi


# ---------------------------------------------------------------------------
# 8. Reinstall: preserve sources/keys/conf/packages/config/state, swap code
# ---------------------------------------------------------------------------
RN="$TMP/reinst"
mkdir -p "$RN/etc" "$RN/mnt/mmc_ovip/media/datastore/ui/HMIApplications/Conn/Internet/qml/InternetHMILib"
printf '44.07.33.32' > "$RN/etc/nactopus-firmware-version"
printf 'stock\n' > "$RN/mnt/mmc_ovip/media/datastore/ui/HMIApplications/Conn/Internet/qml/InternetHMILib/INTERNET_0006SkinLogic.qml"
NACTOPUS_ROOT="$RN" NACTOPUS_TEST_MODE=1 NACTOPUS_SYSTEMCTL="$STUB_BIN/systemctl" \
    PATH="$MD5_STOCK_BIN:$STUB_BIN:$PATH" "$PKG/system/install.sh" --no-reboot
printf 'custom sources\n' > "$RN/opt/nactopus/etc/sources.json"
printf 'custom conf\n' > "$RN/opt/nactopus/etc/nactopus.conf"
printf -- '-----BEGIN PUBLIC KEY-----\nUSER\n-----END PUBLIC KEY-----\n' > "$RN/opt/nactopus/etc/keys/user.pub"
printf 'old official key\n' > "$RN/opt/nactopus/etc/keys/official.pub"
mkdir -p "$RN/opt/nactopus/packages/demo" "$RN/opt/nactopus/config" "$RN/opt/nactopus/state"
printf 'package sentinel\n' > "$RN/opt/nactopus/packages/demo/manifest.json"
printf 'configuration sentinel\n' > "$RN/opt/nactopus/config/demo.json"
printf 'state sentinel\n' > "$RN/opt/nactopus/state/boot-count"
chmod 700 "$RN/opt/nactopus/config" "$RN/opt/nactopus/state"

PKG2="$TMP/pkg2"
cp -R "$PKG" "$PKG2"
printf '9.9.9\n' > "$PKG2/VERSION"
printf 'new ui\n' > "$PKG2/ui/NactopusApp.qml"
printf 'new pages\n' > "$PKG2/pages/pages.txt"
printf '#!/bin/sh\n# new helper\n' > "$PKG2/system/extra-helper.sh"
printf '#!/bin/sh\n# new daemon\n' > "$PKG2/daemon/nactopusd.sh"
printf '#!/bin/sh\n# new sources\n' > "$PKG2/daemon/sources.sh"
printf 'new resolve\n' > "$PKG2/daemon/resolve.jq"
printf 'new ca\n' > "$PKG2/etc/ca-bundle.crt"
printf 'new default conf\n' > "$PKG2/etc/nactopus.conf"
printf 'new default sources\n' > "$PKG2/etc/sources.json"
printf -- '-----BEGIN PUBLIC KEY-----\nNEW\n-----END PUBLIC KEY-----\n' > "$PKG2/etc/keys/new.pub"
printf 'new official default\n' > "$PKG2/etc/keys/official.pub"
printf '\n# reinstall test unit marker\n' >> "$PKG2/system/systemd/nactopusd.service"

if NACTOPUS_ROOT="$RN" NACTOPUS_TEST_MODE=1 NACTOPUS_SYSTEMCTL="$STUB_BIN/systemctl" \
    PATH="$MD5_STOCK_BIN:$STUB_BIN:$PATH" "$PKG2/system/install.sh" --reinstall --no-reboot \
    >"$TMP/reinst.out" 2>"$TMP/reinst.err"; then
    pass "install --reinstall replaces code on an existing installation"
else
    fail "install --reinstall failed: $(cat "$TMP/reinst.err")"
fi
assert_eq "$(cat "$RN/opt/nactopus/VERSION")" "9.9.9" "reinstall swaps VERSION"
assert_eq "$(cat "$RN/opt/nactopus/ui/NactopusApp.qml")" "new ui" "reinstall swaps UI"
assert_eq "$(cat "$RN/opt/nactopus/pages/pages.txt")" "new pages" "reinstall swaps generated pages"
assert_eq "$(cat "$RN/opt/nactopus/daemon/nactopusd.sh")" "#!/bin/sh
# new daemon" "reinstall swaps daemon code"
assert_file "$RN/opt/nactopus/system/extra-helper.sh" "reinstall deploys new system helpers"
assert_eq "$(cat "$RN/opt/nactopus/daemon/sources.sh")" "#!/bin/sh
# new sources" "reinstall deploys daemon/sources.sh"
assert_eq "$(cat "$RN/opt/nactopus/daemon/resolve.jq")" "new resolve" "reinstall deploys daemon/resolve.jq"
assert_eq "$(cat "$RN/opt/nactopus/etc/sources.json")" "custom sources" "reinstall preserves etc/sources.json"
assert_eq "$(cat "$RN/opt/nactopus/etc/nactopus.conf")" "custom conf" "reinstall preserves etc/nactopus.conf"
assert_eq "$(cat "$RN/opt/nactopus/etc/keys/official.pub")" "old official key" "reinstall preserves existing pinned key"
assert_eq "$(cat "$RN/opt/nactopus/etc/keys/user.pub")" "-----BEGIN PUBLIC KEY-----
USER
-----END PUBLIC KEY-----" "reinstall preserves user keys"
assert_eq "$(cat "$RN/opt/nactopus/etc/keys/new.pub")" "-----BEGIN PUBLIC KEY-----
NEW
-----END PUBLIC KEY-----" "reinstall ships newly added public keys"
assert_eq "$(cat "$RN/opt/nactopus/etc/ca-bundle.crt")" "new ca" "reinstall updates ca-bundle.crt"
assert_eq "$(cat "$RN/opt/nactopus/packages/demo/manifest.json")" "package sentinel" "reinstall preserves packages"
assert_eq "$(cat "$RN/opt/nactopus/config/demo.json")" "configuration sentinel" "reinstall preserves config"
assert_eq "$(cat "$RN/opt/nactopus/state/boot-count")" "state sentinel" "reinstall preserves state"
assert_eq "$(stat -c '%a' "$RN/opt/nactopus/config" 2>/dev/null || stat -f '%Lp' "$RN/opt/nactopus/config")" "700" "reinstall preserves config directory mode"
assert_contains "$(cat "$RN/etc/systemd/system/nactopusd.service")" "# reinstall test unit marker" "reinstall replaces systemd unit"
assert_eq "$(readlink "$RN/etc/systemd/system/oip-cpi-mandatory.target.wants/nactopusd.service")" "/etc/systemd/system/nactopusd.service" "reinstall keeps unit activation link"
for leftover in .nactopus-reinstall-journal .nactopus-reinstall-stage .nactopus-reinstall-old .nactopus-reinstall-meta; do
    assert_no_file "$RN/opt/nactopus/$leftover" "reinstall leaves no $leftover"
done

# A fresh install still refuses the existing destination before mutation.
if NACTOPUS_ROOT="$RN" NACTOPUS_TEST_MODE=1 NACTOPUS_SYSTEMCTL="$STUB_BIN/systemctl" \
    PATH="$MD5_STOCK_BIN:$STUB_BIN:$PATH" "$PKG/system/install.sh" --no-reboot \
    >"$TMP/reinst_refuse.out" 2>"$TMP/reinst_refuse.err"; then
    fail "fresh install overwrote reinstalled destination"
else
    pass "fresh install still refuses an existing destination after reinstall"
fi
assert_eq "$(cat "$RN/opt/nactopus/VERSION")" "9.9.9" "fresh refusal preserves reinstalled VERSION"
assert_eq "$(cat "$RN/opt/nactopus/etc/sources.json")" "custom sources" "fresh refusal preserves reinstalled sources"
assert_eq "$(cat "$RN/opt/nactopus/packages/demo/manifest.json")" "package sentinel" "fresh refusal preserves reinstalled packages"

# ---------------------------------------------------------------------------
# 9. Reinstall recovery: injected swap failure restores old code and data
# ---------------------------------------------------------------------------
RB="$TMP/reinst-rb"
mkdir -p "$RB/etc" "$RB/mnt/mmc_ovip/media/datastore/ui/HMIApplications/Conn/Internet/qml/InternetHMILib"
printf '44.07.33.32' > "$RB/etc/nactopus-firmware-version"
printf 'stock\n' > "$RB/mnt/mmc_ovip/media/datastore/ui/HMIApplications/Conn/Internet/qml/InternetHMILib/INTERNET_0006SkinLogic.qml"
NACTOPUS_ROOT="$RB" NACTOPUS_TEST_MODE=1 NACTOPUS_SYSTEMCTL="$STUB_BIN/systemctl" \
    PATH="$MD5_STOCK_BIN:$STUB_BIN:$PATH" "$PKG/system/install.sh" --no-reboot
OLD_VERSION="$(cat "$RB/opt/nactopus/VERSION")"
OLD_UI="$(cat "$RB/opt/nactopus/ui/NactopusApp.qml")"
OLD_DAEMON="$(cat "$RB/opt/nactopus/daemon/nactopusd.sh")"
OLD_CA="$(cat "$RB/opt/nactopus/etc/ca-bundle.crt")"
OLD_UNIT="$(cat "$RB/etc/systemd/system/nactopusd.service")"
printf 'custom sources\n' > "$RB/opt/nactopus/etc/sources.json"
printf 'sentinel user key\n' > "$RB/opt/nactopus/etc/keys/official.pub"
mkdir -p "$RB/opt/nactopus/packages/sentinel" "$RB/opt/nactopus/config" "$RB/opt/nactopus/state"
printf 'pkg\n' > "$RB/opt/nactopus/packages/sentinel/manifest.json"
printf 'cfg\n' > "$RB/opt/nactopus/config/sentinel.json"
printf 'state\n' > "$RB/opt/nactopus/state/keep"
MVBIN="$TMP/mvbin"
mkdir -p "$MVBIN"
cat > "$MVBIN/mv" <<'EOF'
#!/bin/sh
if [ "$#" -eq 2 ]; then
    case "$2" in
        */opt/nactopus/ui)
            if [ ! -e "$MV_FAIL_MARK" ]; then
                : > "$MV_FAIL_MARK"
                exit 1
            fi
            ;;
    esac
fi
exec /bin/mv "$@"
EOF
chmod +x "$MVBIN/mv"
if NACTOPUS_ROOT="$RB" NACTOPUS_TEST_MODE=1 NACTOPUS_SYSTEMCTL="$STUB_BIN/systemctl" \
    MV_FAIL_MARK="$RB/mv-failed" PATH="$MVBIN:$MD5_STOCK_BIN:$STUB_BIN:$PATH" \
    "$PKG2/system/install.sh" --reinstall --no-reboot >"$TMP/rb.out" 2>"$TMP/rb.err"; then
    fail "reinstall succeeded despite injected swap failure"
else
    pass "reinstall fails cleanly on injected code swap failure"
fi
assert_eq "$(cat "$RB/opt/nactopus/VERSION")" "$OLD_VERSION" "failed reinstall restores old VERSION"
assert_eq "$(cat "$RB/opt/nactopus/ui/NactopusApp.qml")" "$OLD_UI" "failed reinstall restores old UI"
assert_eq "$(cat "$RB/opt/nactopus/daemon/nactopusd.sh")" "$OLD_DAEMON" "failed reinstall restores old daemon"
assert_eq "$(cat "$RB/opt/nactopus/etc/ca-bundle.crt")" "$OLD_CA" "failed reinstall preserves old ca-bundle"
assert_eq "$(cat "$RB/opt/nactopus/etc/sources.json")" "custom sources" "failed reinstall preserves sources"
assert_eq "$(cat "$RB/opt/nactopus/etc/keys/official.pub")" "sentinel user key" "failed reinstall preserves pinned key"
assert_eq "$(cat "$RB/opt/nactopus/packages/sentinel/manifest.json")" "pkg" "failed reinstall preserves packages"
assert_eq "$(cat "$RB/opt/nactopus/config/sentinel.json")" "cfg" "failed reinstall preserves config"
assert_eq "$(cat "$RB/opt/nactopus/state/keep")" "state" "failed reinstall preserves state"
assert_eq "$(cat "$RB/etc/systemd/system/nactopusd.service")" "$OLD_UNIT" "failed reinstall restores old systemd unit"
assert_no_file "$RB/opt/nactopus/system/extra-helper.sh" "failed reinstall removes staged new helper"
for leftover in .nactopus-reinstall-journal .nactopus-reinstall-stage .nactopus-reinstall-old .nactopus-reinstall-meta; do
    assert_no_file "$RB/opt/nactopus/$leftover" "failed reinstall leaves no $leftover"
done
NACTOPUS_ROOT="$RB" NACTOPUS_TEST_MODE=1 NACTOPUS_SYSTEMCTL="$STUB_BIN/systemctl" \
    PATH="$MD5_STOCK_BIN:$STUB_BIN:$PATH" "$PKG2/system/install.sh" --reinstall --no-reboot
assert_eq "$(cat "$RB/opt/nactopus/VERSION")" "9.9.9" "reinstall succeeds after a recovered failure"

# ---------------------------------------------------------------------------
# 9b. Reinstall rollback restores units and etc after late metadata failure
# ---------------------------------------------------------------------------
RM="$TMP/reinst-meta"
mkdir -p "$RM/etc" "$RM/mnt/mmc_ovip/media/datastore/ui/HMIApplications/Conn/Internet/qml/InternetHMILib"
printf '44.07.33.32' > "$RM/etc/nactopus-firmware-version"
printf 'stock\n' > "$RM/mnt/mmc_ovip/media/datastore/ui/HMIApplications/Conn/Internet/qml/InternetHMILib/INTERNET_0006SkinLogic.qml"
NACTOPUS_ROOT="$RM" NACTOPUS_TEST_MODE=1 NACTOPUS_SYSTEMCTL="$STUB_BIN/systemctl" \
    PATH="$MD5_STOCK_BIN:$STUB_BIN:$PATH" "$PKG/system/install.sh" --no-reboot
RM_VERSION="$(cat "$RM/opt/nactopus/VERSION")"
RM_UI="$(cat "$RM/opt/nactopus/ui/NactopusApp.qml")"
RM_CA="$(cat "$RM/opt/nactopus/etc/ca-bundle.crt")"
RM_UNIT="$(cat "$RM/etc/systemd/system/nactopusd.service")"
printf 'user key sentinel\n' > "$RM/opt/nactopus/etc/keys/official.pub"
mkdir -p "$RM/opt/nactopus/etc/keys/new.pub" "$RM/opt/nactopus/packages/keep" "$RM/opt/nactopus/config" "$RM/opt/nactopus/state"
printf 'pkg\n' > "$RM/opt/nactopus/packages/keep/manifest.json"
printf 'cfg\n' > "$RM/opt/nactopus/config/keep.json"
printf 'state\n' > "$RM/opt/nactopus/state/keep"
if NACTOPUS_ROOT="$RM" NACTOPUS_TEST_MODE=1 NACTOPUS_SYSTEMCTL="$STUB_BIN/systemctl" \
    PATH="$MD5_STOCK_BIN:$STUB_BIN:$PATH" "$PKG2/system/install.sh" --reinstall --no-reboot \
    >"$TMP/rm.out" 2>"$TMP/rm.err"; then
    fail "reinstall succeeded despite late etc metadata failure"
else
    pass "reinstall fails cleanly on late etc metadata failure"
fi
assert_eq "$(cat "$RM/opt/nactopus/VERSION")" "$RM_VERSION" "late failure restores old VERSION"
assert_eq "$(cat "$RM/opt/nactopus/ui/NactopusApp.qml")" "$RM_UI" "late failure restores old UI"
assert_eq "$(cat "$RM/opt/nactopus/etc/ca-bundle.crt")" "$RM_CA" "late failure restores old ca-bundle"
assert_eq "$(cat "$RM/etc/systemd/system/nactopusd.service")" "$RM_UNIT" "late failure restores old unit"
assert_eq "$(cat "$RM/opt/nactopus/etc/keys/official.pub")" "user key sentinel" "late failure preserves existing key"
assert_eq "$(cat "$RM/opt/nactopus/packages/keep/manifest.json")" "pkg" "late failure preserves packages"
assert_eq "$(cat "$RM/opt/nactopus/config/keep.json")" "cfg" "late failure preserves config"
assert_eq "$(cat "$RM/opt/nactopus/state/keep")" "state" "late failure preserves state"
assert_no_file "$RM/opt/nactopus/system/extra-helper.sh" "late failure removes staged new helper"
assert_no_file "$RM/opt/nactopus/.nactopus-reinstall-journal" "late failure clears journal"

# ---------------------------------------------------------------------------
# 9c. An interrupted swap (simulated kill) is recovered on the next run
# ---------------------------------------------------------------------------
RK="$TMP/reinst-kill"
mkdir -p "$RK/etc" "$RK/mnt/mmc_ovip/media/datastore/ui/HMIApplications/Conn/Internet/qml/InternetHMILib"
printf '44.07.33.32' > "$RK/etc/nactopus-firmware-version"
printf 'stock\n' > "$RK/mnt/mmc_ovip/media/datastore/ui/HMIApplications/Conn/Internet/qml/InternetHMILib/INTERNET_0006SkinLogic.qml"
NACTOPUS_ROOT="$RK" NACTOPUS_TEST_MODE=1 NACTOPUS_SYSTEMCTL="$STUB_BIN/systemctl" \
    PATH="$MD5_STOCK_BIN:$STUB_BIN:$PATH" "$PKG/system/install.sh" --no-reboot
RK_VERSION="$(cat "$RK/opt/nactopus/VERSION")"
printf 'keep sources\n' > "$RK/opt/nactopus/etc/sources.json"
mkdir -p "$RK/opt/nactopus/packages/keep" "$RK/opt/nactopus/config" "$RK/opt/nactopus/state"
printf 'pkg\n' > "$RK/opt/nactopus/packages/keep/manifest.json"
printf 'cfg\n' > "$RK/opt/nactopus/config/keep.json"
printf 'state\n' > "$RK/opt/nactopus/state/keep"
KILLBIN="$TMP/killbin"
mkdir -p "$KILLBIN"
cat > "$KILLBIN/mv" <<'EOF'
#!/bin/sh
if [ "$#" -eq 2 ]; then
    case "$2" in
        */opt/nactopus/ui)
            kill -KILL "$PPID"
            exit 1
            ;;
    esac
fi
exec /bin/mv "$@"
EOF
chmod +x "$KILLBIN/mv"
if NACTOPUS_ROOT="$RK" NACTOPUS_TEST_MODE=1 NACTOPUS_SYSTEMCTL="$STUB_BIN/systemctl" \
    PATH="$KILLBIN:$MD5_STOCK_BIN:$STUB_BIN:$PATH" "$PKG2/system/install.sh" --reinstall --no-reboot \
    >"$TMP/rk.out" 2>"$TMP/rk.err"; then
    fail "interrupted reinstall unexpectedly succeeded"
else
    pass "simulated power loss leaves journal mid-swap"
fi
assert_file "$RK/opt/nactopus/.nactopus-reinstall-journal" "interrupted reinstall retains recovery journal"
NACTOPUS_ROOT="$RK" NACTOPUS_TEST_MODE=1 NACTOPUS_SYSTEMCTL="$STUB_BIN/systemctl" \
    PATH="$MD5_STOCK_BIN:$STUB_BIN:$PATH" "$PKG2/system/install.sh" --reinstall --no-reboot
assert_eq "$(cat "$RK/opt/nactopus/VERSION")" "9.9.9" "next reinstall recovers interrupted swap and completes"
assert_eq "$(cat "$RK/opt/nactopus/etc/sources.json")" "keep sources" "interrupted recovery preserves sources"
assert_eq "$(cat "$RK/opt/nactopus/packages/keep/manifest.json")" "pkg" "interrupted recovery preserves packages"
assert_eq "$(cat "$RK/opt/nactopus/config/keep.json")" "cfg" "interrupted recovery preserves config"
assert_eq "$(cat "$RK/opt/nactopus/state/keep")" "state" "interrupted recovery preserves state"
for leftover in .nactopus-reinstall-journal .nactopus-reinstall-stage .nactopus-reinstall-old .nactopus-reinstall-meta; do
    assert_no_file "$RK/opt/nactopus/$leftover" "interrupted recovery leaves no $leftover"
done

# ---------------------------------------------------------------------------
# 10. Target capability probe: refuse unsupported signing before mutation
# ---------------------------------------------------------------------------
BADOSSL="$TMP/badopenssl"
mkdir -p "$BADOSSL"
cat > "$BADOSSL/openssl" <<'EOF'
#!/bin/sh
exit 1
EOF
chmod +x "$BADOSSL/openssl"
SI="$TMP/signing-refusal"
mkdir -p "$SI/etc" "$SI/mnt/mmc_ovip/media/datastore/ui/HMIApplications/Conn/Internet/qml/InternetHMILib"
printf '44.07.33.32' > "$SI/etc/nactopus-firmware-version"
printf 'stock\n' > "$SI/mnt/mmc_ovip/media/datastore/ui/HMIApplications/Conn/Internet/qml/InternetHMILib/INTERNET_0006SkinLogic.qml"
if NACTOPUS_ROOT="$SI" NACTOPUS_TEST_MODE=1 NACTOPUS_SYSTEMCTL="$STUB_BIN/systemctl" \
    PATH="$BADOSSL:$MD5_STOCK_BIN:$STUB_BIN:$PATH" "$PKG/system/install.sh" --no-reboot \
    >"$TMP/signing.out" 2>"$TMP/signing.err"; then
    fail "install accepted unsupported target signing"
else
    pass "install refuses unsupported target OpenSSL without downgrade"
fi
assert_no_file "$SI/opt/nactopus" "signing refusal mutates no installation"
assert_contains "$(cat "$TMP/signing.err")" "signing" "signing refusal explains unsupported signing"

# Malformed/private key material is rejected before installation too.
PKG3="$TMP/pkg3"
cp -R "$PKG" "$PKG3"
printf -- '-----BEGIN PRIVATE KEY-----\nSECRET\n-----END PRIVATE KEY-----\n' > "$PKG3/etc/keys/private.pub"
SJ="$TMP/private-key-refusal"
mkdir -p "$SJ/etc" "$SJ/mnt/mmc_ovip/media/datastore/ui/HMIApplications/Conn/Internet/qml/InternetHMILib"
printf '44.07.33.32' > "$SJ/etc/nactopus-firmware-version"
printf 'stock\n' > "$SJ/mnt/mmc_ovip/media/datastore/ui/HMIApplications/Conn/Internet/qml/InternetHMILib/INTERNET_0006SkinLogic.qml"
if NACTOPUS_ROOT="$SJ" NACTOPUS_TEST_MODE=1 NACTOPUS_SYSTEMCTL="$STUB_BIN/systemctl" \
    PATH="$MD5_STOCK_BIN:$STUB_BIN:$PATH" "$PKG3/system/install.sh" --no-reboot \
    >"$TMP/private.out" 2>"$TMP/private.err"; then
    fail "install accepted private key material"
else
    pass "install rejects private key material in etc/keys"
fi
assert_no_file "$SJ/opt/nactopus" "private key refusal mutates no installation"

# ---------------------------------------------------------------------------
# 11. Deploy interfaces: --reinstall, target probe, helpers/keys bundling
# ---------------------------------------------------------------------------
if python3 - "$REPO_ROOT" <<'PY'
import importlib.util
import sys
from pathlib import Path
from unittest import mock

repo = Path(sys.argv[1])
spec = importlib.util.spec_from_file_location("deploy_under_test", repo / "tools" / "deploy.py")
deploy = importlib.util.module_from_spec(spec)
spec.loader.exec_module(deploy)

parser = deploy.build_parser()
args = parser.parse_args(["install", "--reinstall", "--allow-no-deps", "stock"])
assert args.reinstall is True and args.reboot is False and args.tile == "tab"
assert parser.parse_args(["setup", "--reinstall"]).reinstall is True

with mock.patch.object(deploy, "ssh_run", return_value=(1, b"", b"target OpenSSL lacks signing support")) as run:
    try:
        deploy.probe_target_capabilities("host", "root")
    except deploy.DeployError as exc:
        assert "signing" in str(exc).lower() or "capability" in str(exc).lower()
    else:
        raise AssertionError("unsupported target signing was accepted")
    probe_cmd = run.call_args.args[2]
    assert "openssl" in probe_cmd and "dgst" in probe_cmd and "3072" in probe_cmd
with mock.patch.object(deploy, "ssh_run", return_value=(0, b"openssl OpenSSL 1.0.2k\n", b"")):
    assert "openssl" in deploy.probe_target_capabilities("host", "root")

stamp = []
def fake_probe(host, user="root"):
    stamp.append("probe")
def fake_build(stock, out, **kwargs):
    Path(out).write_bytes(b"bundle")
    stamp.append("build")
def fake_remote(host, user, command, data=None):
    stamp.append(("upload", command))
    return 0
dispatch_args = parser.parse_args(["install", "--reinstall", "--allow-no-deps", "stock"])
dispatch_args.user = "root"
with mock.patch.object(deploy, "probe_target_capabilities", side_effect=fake_probe), \
     mock.patch.object(deploy, "build_bundle", side_effect=fake_build), \
     mock.patch.object(deploy, "remote_text", side_effect=fake_remote):
    assert deploy.cmd_install(dispatch_args, "host") == 0
assert stamp[0] == "probe" and stamp[1] == "build" and stamp[2][0] == "upload"
command = stamp[2][1]
assert "--reinstall" in command and "--no-reboot" in command
assert "/tmp/nactopus-install/system/install.sh" in command
PY
then
    pass "deploy install --reinstall probes target and forwards --reinstall"
else
    fail "deploy reinstall/probe interface check failed"
fi

if python3 - "$REPO_ROOT" "$TMP" <<'PY'
import importlib.util
import sys
from pathlib import Path
from unittest import mock

repo = Path(sys.argv[1])
tmp = Path(sys.argv[2])
spec = importlib.util.spec_from_file_location("deploy_bundle_test", repo / "tools" / "deploy.py")
deploy = importlib.util.module_from_spec(spec)
spec.loader.exec_module(deploy)

root = tmp / "bundle-repo"
for icon in ("nactopus", "nactopus_click", "nactopus_disable"):
    p = root / "ui" / "icons" / icon
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_bytes(b"icon")
logo = root / "ui" / "assets" / "nactopus-logo.png"
logo.parent.mkdir(parents=True, exist_ok=True)
logo.write_bytes(b"logo")
(root / "ui" / "NactopusApp.qml").write_text("import QtQuick 2.0\n")
for rel, data in {
    "system/install.sh": "#!/bin/sh\n",
    "daemon/nactopusd.sh": "#!/bin/sh\n",
    "daemon/nactopus-pkg.sh": "#!/bin/sh\n",
    "daemon/sources.sh": "#!/bin/sh\n",
    "daemon/resolve.jq": ".packages[]\n",
    "etc/sources.json": "{}\n",
    "etc/nactopus.conf": "NACTOPUS_TEST=1\n",
    "etc/keys/official.pub": "-----BEGIN PUBLIC KEY-----\nTEST\n-----END PUBLIC KEY-----\n",
    "etc/keys/user.pub": "-----BEGIN PUBLIC KEY-----\nUSER\n-----END PUBLIC KEY-----\n",
}.items():
    p = root / rel
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(data)
stock = tmp / "bundle-stock"
stock.mkdir(parents=True, exist_ok=True)
(stock / deploy.STOCK_NAME).write_bytes(b"stock")
fake_pages = mock.Mock()
fake_pages.make.return_value = ({"page.qml": b"page"}, "stock page changed place name program unit\n", [])
with mock.patch.object(deploy, "load_make_pages", return_value=fake_pages):
    files, _ = deploy.bundle_files(stock, repo_root=root, allow_no_deps=True)
    for rel in ("daemon/sources.sh", "daemon/resolve.jq", "etc/keys/official.pub", "etc/keys/user.pub"):
        assert rel in files, rel
    assert files["pages/page.qml"] == b"page"
    (root / "etc" / "keys" / "leak.pub").write_text("-----BEGIN PRIVATE KEY-----\nSECRET\n")
    try:
        deploy.bundle_files(stock, repo_root=root, allow_no_deps=True)
    except deploy.DeployError:
        pass
    else:
        raise AssertionError("bundle accepted private key material")
    (root / "etc" / "keys" / "leak.pub").unlink()
    (root / "etc" / "keys" / "notes.txt").write_text("not a key\n")
    try:
        deploy.bundle_files(stock, repo_root=root, allow_no_deps=True)
    except deploy.DeployError:
        pass
    else:
        raise AssertionError("bundle accepted non-.pub key file")
PY
then
    pass "deploy bundle includes helpers/key pins and rejects private or non-public key files"
else
    fail "deploy bundle keys/helpers check failed"
fi

printf '\nSummary: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
