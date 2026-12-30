#!/bin/sh
set -eu
STATE_DIR="${NACTOPUS_ROOT:-/opt/nactopus}/state/configurable_utility"
rm -rf "$STATE_DIR"
exit 0
