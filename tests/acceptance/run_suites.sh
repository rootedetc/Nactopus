#!/bin/sh
# Run every mandatory host suite listed in docs/FIRST_RELEASE.md.
# Fails when a mandatory suite file is missing or any suite fails.
# Host-only: no network, emulator, device, commits or external actions.
set -u

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
cd "$ROOT" || exit 1

FAIL=0

require_suite() {
    _file=$1
    if [ ! -f "$_file" ]; then
        printf '[MISSING SUITE] %s (mandatory first-release suite absent)\n' "$_file" >&2
        FAIL=1
        return 1
    fi
    return 0
}

run_suite() {
    _label=$1
    shift
    printf '\n=== %s ===\n' "$_label"
    if "$@"; then
        printf '[SUITE PASS] %s\n' "$_label"
    else
        printf '[SUITE FAIL] %s\n' "$_label" >&2
        FAIL=1
    fi
}

# Baseline suites (existing commands).
run_suite "tests/test_tools.py" python3 tests/test_tools.py
run_suite "tests/test_daemon.sh" sh tests/test_daemon.sh
run_suite "tests/test_system.sh" bash tests/test_system.sh
run_suite "tests/test_ui.js" node tests/test_ui.js

# Mandatory first-release owner suites. The unittest discovery command below
# also runs test_sdk.py, test_publish.py and test_launcher.py when present;
# verify their presence explicitly so missing files fail CI.
for _mandatory in tests/test_sdk.py tests/test_publish.py tests/test_launcher.py \
    tests/test_sources.sh tests/test_resolver.sh tests/test_ipc.sh; do
    require_suite "$_mandatory" || :
done

run_suite "unittest discover tests/test_*.py" python3 -m unittest discover -s tests -p 'test_*.py'

if [ -f tests/test_sources.sh ]; then
    run_suite "tests/test_sources.sh" sh tests/test_sources.sh
else
    printf '\n[SKIPPED MANDATORY] tests/test_sources.sh missing (counted as failure)\n' >&2
fi
if [ -f tests/test_resolver.sh ]; then
    run_suite "tests/test_resolver.sh" sh tests/test_resolver.sh
else
    printf '\n[SKIPPED MANDATORY] tests/test_resolver.sh missing (counted as failure)\n' >&2
fi
if [ -f tests/test_ipc.sh ]; then
    run_suite "tests/test_ipc.sh" sh tests/test_ipc.sh
else
    printf '\n[SKIPPED MANDATORY] tests/test_ipc.sh missing (counted as failure)\n' >&2
fi

printf '\n=== summary ===\n'
if [ "$FAIL" -eq 0 ]; then
    printf 'All mandatory host suites passed locally.\n'
    printf 'Emulator/device/external evidence is not implied; see docs/RELEASE_EVIDENCE.md.\n'
    exit 0
fi
printf 'Mandatory host suites missing or failed. See output above and docs/RELEASE_EVIDENCE.md.\n' >&2
exit 1
