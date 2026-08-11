#!/usr/bin/env bash
# Legacy entry — delegates to project skill script.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
exec "${SCRIPT_DIR}/../reset-permissions.sh" "$@"
