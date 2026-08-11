#!/usr/bin/env bash
set -uo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
PHASE="${1:-}"
URL_FILE="${URL_FILE:-$ROOT_DIR/e2e/auto-region/urls.txt}"
REPORTS_DIR="${REPORTS_DIR:-$ROOT_DIR/e2e/auto-region/reports}"
INDEX="${AUTO_REGION_DIAGNOSTICS_INDEX:-$HOME/Library/Containers/dev.meact.MeactShotNote/Data/Documents/meact-screenshot/diagnostics/auto-region/index.html}"
APP_PATH="${APP_PATH:-/Applications/MeactShotNote.app}"
COLLECTOR="$ROOT_DIR/e2e/auto-region/collect.py"

if [[ "$PHASE" != "before" && "$PHASE" != "after" ]]; then
  echo "Usage: $0 before|after" >&2
  exit 2
fi

MAP_FILE="$(mktemp)"
KNOWN_FILE="$(mktemp)"
LOG_FILE="$(mktemp)"
CACHE_DIR="$(mktemp -d)"
finished=0

finish() {
  local status=$?
  if [[ $finished -eq 0 ]]; then
    local expected
    expected="$(grep -Ev '^[[:space:]]*(#|$)' "$URL_FILE" | wc -l | tr -d ' ')"
    python3 "$COLLECTOR" collect \
      --index "$INDEX" --map "$MAP_FILE" --reports "$REPORTS_DIR" \
      --phase "$PHASE" --expected "$expected" --log "$LOG_FILE" \
      --session-cache "$CACHE_DIR" || true
  fi
  rm -f "$MAP_FILE" "$KNOWN_FILE" "$LOG_FILE"
  rm -rf "$CACHE_DIR"
  exit "$status"
}
trap finish EXIT
exec > >(tee "$LOG_FILE") 2>&1

[[ -f "$URL_FILE" ]] || { echo "URL file not found: $URL_FILE"; exit 1; }
[[ -f "$INDEX" ]] || { echo "Diagnostics index not found: $INDEX"; exit 1; }
[[ -d "$APP_PATH" ]] || { echo "App not found: $APP_PATH"; exit 1; }

while IFS= read -r url; do
  [[ -z "$url" || "$url" == \#* ]] && continue
  python3 "$COLLECTOR" list --index "$INDEX" >"$KNOWN_FILE"
  osascript - "$url" <<'APPLESCRIPT'
	on run argv
	  set targetURL to item 1 of argv
	  tell application "Google Chrome"
	    activate
	    repeat with windowIndex from 1 to count of windows
	      repeat with tabIndex from 1 to count of tabs of window windowIndex
	        if URL of tab tabIndex of window windowIndex starts with targetURL then
	          set active tab index of window windowIndex to tabIndex
	          set index of window windowIndex to 1
	          set bounds of window windowIndex to {80, 80, 1600, 1050}
	          return
	        end if
	      end repeat
	    end repeat
	    error "Chrome tab not found: " & targetURL
	  end tell
	end run
APPLESCRIPT
  swift -e 'import CoreGraphics; CGWarpMouseCursorPosition(CGPoint(x: 800, y: 500))'
  sleep "${PAGE_WAIT_SECONDS:-3}"
  osascript -e 'tell application "MeactShotNote" to quit' >/dev/null 2>&1 || true
  open -g -n "$APP_PATH" --args --e2e-auto-pick-after-launch
  sleep "${PICK_WAIT_SECONDS:-4}"
  osascript <<'APPLESCRIPT'
tell application "System Events"
  key code 53
end tell
APPLESCRIPT
  href="$(python3 "$COLLECTOR" wait --index "$INDEX" --known "$KNOWN_FILE")" || exit 1
  session="${href%/report.html}"
  session="${session##*/}"
  cp -R "$(dirname "$INDEX")/recent/$session" "$CACHE_DIR/$session"
  printf '%s\t%s\n' "$url" "$href" >>"$MAP_FILE"
  echo "collected: $url -> $href"
done <"$URL_FILE"

expected="$(grep -Ev '^[[:space:]]*(#|$)' "$URL_FILE" | wc -l | tr -d ' ')"
python3 "$COLLECTOR" collect \
  --index "$INDEX" --map "$MAP_FILE" --reports "$REPORTS_DIR" \
  --phase "$PHASE" --expected "$expected" --log "$LOG_FILE" \
  --session-cache "$CACHE_DIR"
finished=1
