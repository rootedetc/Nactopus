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
printf 'NACTOPUS_TEST=1\n' > "$PKG/etc/nactopus.conf"
printf 'CERT\n' > "$PKG/etc/ca-bundle.crt"
printf '#!/bin/sh\n' > "$PKG/bin/curl"
printf '#!/bin/sh\n' > "$PKG/bin/jq"
printf '0.2.0\n' > "$PKG/VERSION"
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
assert_file "$I1/opt/nactopus/VERSION" "install copies VERSION"
assert_eq "$(cat "$I1/opt/nactopus/VERSION")" "0.2.0" "install writes VERSION content"
version_mode="$(stat -f '%Lp' "$I1/opt/nactopus/VERSION" 2>/dev/null || stat -c '%a' "$I1/opt/nactopus/VERSION")"
assert_eq "$version_mode" "644" "install sets VERSION mode 0644"
assert_eq "$(cat "$I1/opt/nactopus/wave")" "Wave 4" "install writes Wave 4"
for u in nactopus-rescue nactopus-rescue-watch nactopus-overlay nactopus-guard nactopusd; do
    assert_eq "$(readlink "$wants/$u.service")" "/etc/systemd/system/$u.service" "install activates $u.service"
    assert_file "$I1/etc/systemd/system/$u.service" "install deploys $u.service"
done

mkdir -p "$I1/run/nactopus" "$I1/proc" "$I1/opt/nactopus/packages/on" "$I1/opt/nactopus/packages/off"
touch "$I1/opt/nactopus/packages/off/DISABLED"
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
assert_eq "$(cat "$I1/disable.log")" "disable on" "uninstall disables only enabled packages"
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

printf '\nSummary: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
