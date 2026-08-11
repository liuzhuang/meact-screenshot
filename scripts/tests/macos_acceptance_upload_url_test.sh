#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
ACCEPTANCE_SCRIPT="$ROOT_DIR/scripts/macos_acceptance.sh"

bash -c '
set -euo pipefail
source "$0" --self-test >/dev/null

test_domain="dev.meact.MeactShotNote.acceptance-test.$$"
cleanup_test_domain() {
  defaults delete "$test_domain" >/dev/null 2>&1 || true
}
trap cleanup_test_domain EXIT

APP_BUNDLE_ID="$test_domain"
original_url="https://example.invalid/original"
temporary_url="http://127.0.0.1:18765/upload"

defaults write "$APP_BUNDLE_ID" uploadUrl "$original_url" >/dev/null
override_upload_url "$temporary_url"
test "$(defaults read "$APP_BUNDLE_ID" uploadUrl)" = "$temporary_url"
restore_upload_url
test "$(defaults read "$APP_BUNDLE_ID" uploadUrl)" = "$original_url"

defaults delete "$APP_BUNDLE_ID" uploadUrl >/dev/null
override_upload_url "$temporary_url"
restore_upload_url
if defaults read "$APP_BUNDLE_ID" uploadUrl >/dev/null 2>&1; then
  echo "uploadUrl should be absent after restore" >&2
  exit 1
fi

echo "acceptance upload URL restore test passed"
' "$ACCEPTANCE_SCRIPT"
