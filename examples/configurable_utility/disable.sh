#!/bin/sh
set -eu
STATE_DIR="${NACTOPUS_ROOT:-/opt/nactopus}/state/configurable_utility"
rm -f "$STATE_DIR/active" "$STATE_DIR/enabled_feature" "$STATE_DIR/level" "$STATE_DIR/mode"
exit 0
