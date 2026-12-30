#!/bin/sh
set -eu
STATE_DIR="${NACTOPUS_ROOT:-/opt/nactopus}/state/configurable_utility"
mkdir -p "$STATE_DIR"
JQ="${NACTOPUS_JQ:-/opt/nactopus/bin/jq}"
if [ ! -x "$JQ" ]; then
    JQ=jq
fi
CFG="${NACTOPUS_CONFIG:-}"
enabled="true"
level="4"
mode="Standard"
if [ -n "$CFG" ] && [ -r "$CFG" ]; then
    enabled=$("$JQ" -r 'if .enabled_feature == false then "false" else "true" end' "$CFG")
    level=$("$JQ" -r '.level // 4' "$CFG")
    mode=$("$JQ" -r '.mode // "Standard"' "$CFG")
fi
printf '%s\n' "$enabled" > "$STATE_DIR/enabled_feature"
printf '%s\n' "$level" > "$STATE_DIR/level"
printf '%s\n' "$mode" > "$STATE_DIR/mode"
exit 0
