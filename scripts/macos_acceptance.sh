#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT="$ROOT_DIR/macosApp/MeactShotNote/MeactShotNote.xcodeproj"
SCHEME="MeactShotNote"
CONFIGURATION="Debug"
APP_BUNDLE_ID="dev.meact.MeactShotNote"
PORT="${PORT:-18765}"
UPLOAD_DIR="${UPLOAD_DIR:-/tmp/note-screenshot-acceptance/uploads}"
SERVER_LOG="${SERVER_LOG:-/tmp/note-screenshot-acceptance/server.log}"
SERVER_PID=""
UPLOAD_URL_OVERRIDE_ACTIVE=0
UPLOAD_URL_WAS_PRESENT=0
PREVIOUS_UPLOAD_URL=""

usage() {
  cat <<'EOF'
Usage:
  scripts/macos_acceptance.sh
  SKIP_SCREEN_RECORDING_PREFLIGHT=1 scripts/macos_acceptance.sh
  ACCEPTANCE_TIMEOUT_SECONDS=300 scripts/macos_acceptance.sh
  scripts/macos_acceptance.sh --self-test

This verifies the current macOS app on the main display only:
  1. Builds the Debug app.
  2. Checks Screen Recording permission.
  3. Starts a local upload receiver.
  4. Temporarily writes a local upload URL to UserDefaults.
  5. Launches the app.
  6. Waits for one area screenshot upload and one long screenshot upload.

macOS permissions cannot be granted by script. If Screen Recording is missing,
the script opens System Settings and asks you to grant it manually.

Set SKIP_SCREEN_RECORDING_PREFLIGHT=1 when the launched MeactShotNote build is
already authorized. The shell preflight checks the caller, not another app.

Set ACCEPTANCE_TIMEOUT_SECONDS to extend the default 120-second wait for each
manual upload step.

The previous upload URL is restored when the script exits, including failures
and timeouts.
EOF
}

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || {
    echo "Missing command: $1"
    exit 1
  }
}

override_upload_url() {
  local temporary_url="$1"
  local previous_url=""

  if [ "$UPLOAD_URL_OVERRIDE_ACTIVE" = "1" ]; then
    echo "Upload URL override is already active" >&2
    return 1
  fi

  if previous_url="$(defaults read "$APP_BUNDLE_ID" uploadUrl 2>/dev/null)"; then
    UPLOAD_URL_WAS_PRESENT=1
    PREVIOUS_UPLOAD_URL="$previous_url"
  else
    UPLOAD_URL_WAS_PRESENT=0
    PREVIOUS_UPLOAD_URL=""
  fi

  defaults write "$APP_BUNDLE_ID" uploadUrl "$temporary_url" >/dev/null
  UPLOAD_URL_OVERRIDE_ACTIVE=1
}

restore_upload_url() {
  [ "$UPLOAD_URL_OVERRIDE_ACTIVE" = "1" ] || return 0

  if [ "$UPLOAD_URL_WAS_PRESENT" = "1" ]; then
    defaults write "$APP_BUNDLE_ID" uploadUrl "$PREVIOUS_UPLOAD_URL" >/dev/null
  else
    defaults delete "$APP_BUNDLE_ID" uploadUrl >/dev/null 2>&1 || true
  fi

  UPLOAD_URL_OVERRIDE_ACTIVE=0
  UPLOAD_URL_WAS_PRESENT=0
  PREVIOUS_UPLOAD_URL=""
}

cleanup_acceptance() {
  if [ -n "$SERVER_PID" ]; then
    kill "$SERVER_PID" >/dev/null 2>&1 || true
    SERVER_PID=""
  fi
  restore_upload_url || true
}

self_test() {
  require_cmd xcodebuild
  require_cmd python3
  require_cmd osascript
  require_cmd defaults
  test -d "$PROJECT" || {
    echo "Missing Xcode project: $PROJECT"
    exit 1
  }
  echo "self-test passed"
}

screen_recording_ok() {
  swift -e 'import CoreGraphics; import Glibc; exit(CGPreflightScreenCaptureAccess() ? 0 : 1)' >/dev/null 2>&1
}

ensure_screen_recording_permission() {
  if screen_recording_ok; then
    echo "Screen Recording permission: granted"
    return
  fi

  echo "Screen Recording permission is missing."
  echo "Opening System Settings. Enable it for MeactShotNote Debug / MeactShotNote, then run this script again."
  open "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture" || true
  exit 2
}

build_app() {
  echo "Building macOS Debug app..."
  xcodebuild \
    -project "$PROJECT" \
    -scheme "$SCHEME" \
    -configuration "$CONFIGURATION" \
    build >/tmp/note-screenshot-acceptance-xcodebuild.log

  local app_path
  app_path="$(find "$HOME/Library/Developer/Xcode/DerivedData" -path "*/Build/Products/$CONFIGURATION/MeactShotNote Debug.app" -type d -print -quit)"
  test -d "$app_path" || {
    echo "Build finished, but app bundle was not found."
    echo "See /tmp/note-screenshot-acceptance-xcodebuild.log"
    exit 1
  }
  echo "$app_path"
}

start_upload_server() {
  rm -rf "$UPLOAD_DIR"
  mkdir -p "$UPLOAD_DIR" "$(dirname "$SERVER_LOG")"

  python3 - "$UPLOAD_DIR" "$PORT" >"$SERVER_LOG" 2>&1 <<'PY' &
import http.server
import pathlib
import socketserver
import sys
import time

upload_dir = pathlib.Path(sys.argv[1])
port = int(sys.argv[2])

class Handler(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        length = int(self.headers.get("Content-Length", "0"))
        body = self.rfile.read(length)
        target = upload_dir / f"upload-{int(time.time() * 1000)}.bin"
        target.write_bytes(body)
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b"ok")

    def log_message(self, fmt, *args):
        return

with socketserver.TCPServer(("127.0.0.1", port), Handler) as server:
    server.serve_forever()
PY
  SERVER_PID=$!
  sleep 0.5
  echo "Upload receiver: http://127.0.0.1:$PORT/upload"
}

upload_count() {
  find "$UPLOAD_DIR" -type f -name 'upload-*.bin' 2>/dev/null | wc -l | tr -d ' '
}

wait_for_next_upload() {
  local label="$1"
  local before="$2"
  local timeout_seconds="${ACCEPTANCE_TIMEOUT_SECONDS:-120}"
  local deadline=$((SECONDS + timeout_seconds))

  echo ""
  echo "$label"
  echo "Waiting for an upload. You have $timeout_seconds seconds."

  while [ "$SECONDS" -lt "$deadline" ]; do
    local now
    now="$(upload_count)"
    if [ "$now" -gt "$before" ]; then
      echo "Received upload: $label"
      return 0
    fi
    sleep 1
  done

  echo "Timed out waiting for upload: $label"
  echo "Server log: $SERVER_LOG"
  return 1
}

launch_app() {
  local app_path="$1"
  override_upload_url "http://127.0.0.1:$PORT/upload"
  open -n "$app_path"
  echo "Launched: $app_path"
}

run_acceptance() {
  require_cmd xcodebuild
  require_cmd python3
  require_cmd swift
  require_cmd defaults

  if ! [[ "${ACCEPTANCE_TIMEOUT_SECONDS:-120}" =~ ^[1-9][0-9]*$ ]]; then
    echo "ACCEPTANCE_TIMEOUT_SECONDS must be a positive integer"
    exit 1
  fi

  if [ "${SKIP_SCREEN_RECORDING_PREFLIGHT:-0}" = "1" ]; then
    echo "Screen Recording preflight: skipped; relying on MeactShotNote permission"
  else
    ensure_screen_recording_permission
  fi
  local app_path
  app_path="$(build_app | tail -n 1)"
  trap cleanup_acceptance EXIT
  start_upload_server
  launch_app "$app_path"

  cat <<'EOF'

Manual steps for this run:
  1. Use the menu bar app or hotkey to take an area screenshot on the main display.
  2. Click the complete/upload action.
EOF
  local before
  before="$(upload_count)"
  wait_for_next_upload "Area screenshot upload" "$before"

  cat <<'EOF'

  3. Start another area selection on the main display.
  4. Click long screenshot, scroll a real page, then finish.
EOF
  before="$(upload_count)"
  wait_for_next_upload "Long screenshot upload" "$before"

  echo ""
  echo "macOS acceptance passed for main-display area capture, long capture, and upload."
  echo "Uploads saved in: $UPLOAD_DIR"
}

case "${1:-}" in
  --help|-h)
    usage
    ;;
  --self-test)
    self_test
    ;;
  "")
    run_acceptance
    ;;
  *)
    usage
    exit 1
    ;;
esac
