#!/usr/bin/env bash
set -euo pipefail

WECHAT_BUNDLE_ID="com.tencent.xinWeChat"
WECHAT_PROCESS="WeChat"

usage() {
  cat <<'USAGE'
Usage:
  wechat-automation.sh activate
  wechat-automation.sh capture <png-path>
  wechat-automation.sh capture-fast <png-path>
  wechat-automation.sh search <keyword>
  wechat-automation.sh send <message>
  wechat-automation.sh search-send <keyword> <message>
  wechat-automation.sh monitor <contact> [poll-seconds]
  wechat-automation.sh stop-monitor

Notes:
  - Requires macOS Accessibility permission for Cursor/terminal.
  - `send` pastes from clipboard, then presses Enter.
  - Use `capture` after `activate` to verify the visible chat before replying.
  - `monitor` writes /tmp/wechat-monitor-latest.png and emits AGENT_WECHAT_FAST_TICK.
  - `stop-monitor` requests a graceful stop and clears monitor state.
USAGE
}

json_escape() {
  local value="$1"
  value="${value//\\/\\\\}"
  value="${value//\"/\\\"}"
  value="${value//$'\n'/\\n}"
  printf '%s' "$value"
}

max_int() {
  local left="$1"
  local right="$2"
  if (( left > right )); then
    printf '%s' "$left"
  else
    printf '%s' "$right"
  fi
}

activate_wechat() {
  open -b "$WECHAT_BUNDLE_ID" >/dev/null 2>&1 || true
  sleep 0.8
  osascript <<APPLESCRIPT
tell application id "$WECHAT_BUNDLE_ID"
  reopen
  activate
end tell

delay 0.6

tell application "System Events"
  set frontmost of process "$WECHAT_PROCESS" to true
end tell
APPLESCRIPT
}

activate_wechat_fast() {
  open -b "$WECHAT_BUNDLE_ID" >/dev/null 2>&1 || true
  osascript <<APPLESCRIPT
tell application id "$WECHAT_BUNDLE_ID"
  activate
end tell

delay 0.15

tell application "System Events"
  set frontmost of process "$WECHAT_PROCESS" to true
end tell
APPLESCRIPT
}

capture_wechat() {
  local out_path="$1"
  activate_wechat
  sleep 0.3
  screencapture -x "$out_path"
}

capture_wechat_fast() {
  local out_path="$1"
  activate_wechat_fast
  sleep 0.1
  screencapture -x "$out_path"
}

search_chat() {
  local keyword="$1"
  activate_wechat
  osascript - "$keyword" <<'APPLESCRIPT'
on run argv
set keyword to item 1 of argv

tell application "System Events"
  set frontmost of process "WeChat" to true
  delay 0.2
  keystroke "f" using {command down}
  delay 0.4
  keystroke "a" using {command down}
  delay 0.1
  keystroke keyword
  delay 1.0
  key code 36
end tell
end run
APPLESCRIPT
}

send_message() {
  local message="$1"
  activate_wechat
  osascript - "$message" <<'APPLESCRIPT'
on run argv
set message to item 1 of argv
set the clipboard to message

tell application "System Events"
  set frontmost of process "WeChat" to true
  delay 0.2
  keystroke "v" using {command down}
  delay 0.2
  key code 36
end tell
end run
APPLESCRIPT
}

cleanup_monitor_state() {
  local state_dir="${1:-${WECHAT_MONITOR_STATE_DIR:-/tmp/wechat-monitor-state}}"
  rmdir "$state_dir/check.lock" 2>/dev/null || true
  rm -f "$state_dir/pid" "$state_dir/stop_requested"
}

monitor_chat() {
  local contact="${1:-${WECHAT_CONTACT:-}}"
  local poll_seconds="${2:-${POLL_SECONDS:-1}}"
  local max_ticks="${WECHAT_MONITOR_MAX_TICKS:-0}"
  local latest_path="${WECHAT_MONITOR_SCREENSHOT:-/tmp/wechat-monitor-latest.png}"
  local state_dir="${WECHAT_MONITOR_STATE_DIR:-/tmp/wechat-monitor-state}"
  local dry_run="${WECHAT_MONITOR_DRY_RUN:-0}"

  [[ -n "$contact" ]] || { echo "monitor requires a contact" >&2; exit 2; }
  [[ "$poll_seconds" =~ ^[0-9]+$ ]] || { echo "poll-seconds must be a positive integer" >&2; exit 2; }
  [[ "$max_ticks" =~ ^[0-9]+$ ]] || { echo "WECHAT_MONITOR_MAX_TICKS must be a non-negative integer" >&2; exit 2; }
  (( poll_seconds >= 1 )) || { echo "poll-seconds must be >= 1" >&2; exit 2; }

  mkdir -p "$state_dir"
  printf '%s\n' "$contact" >"$state_dir/contact"
  printf '%s\n' "$poll_seconds" >"$state_dir/poll_seconds"
  printf '%s\n' "$$" >"$state_dir/pid"
  rm -f "$state_dir/stop_requested"
  : >"$state_dir/last_reply_summary"

  if [[ "$dry_run" != "1" && "${WECHAT_MONITOR_SKIP_SEARCH:-0}" != "1" ]]; then
    search_chat "$contact"
  fi

  local escaped_contact
  escaped_contact="$(json_escape "$contact")"
  local lock_dir="$state_dir/check.lock"
  local tick=0
  local failures=0
  WECHAT_MONITOR_LOCK_DIR="$lock_dir"
  WECHAT_MONITOR_STATE_DIR_ACTIVE="$state_dir"
  trap 'cleanup_monitor_state "${WECHAT_MONITOR_STATE_DIR_ACTIVE:-/tmp/wechat-monitor-state}"' EXIT
  trap 'cleanup_monitor_state "${WECHAT_MONITOR_STATE_DIR_ACTIVE:-/tmp/wechat-monitor-state}"; exit 0' INT TERM

  while true; do
    if [[ -f "$state_dir/stop_requested" ]]; then
      printf 'AGENT_WECHAT_FAST_STOPPED {"contact":"%s","reason":"requested"}\n' "$escaped_contact"
      break
    fi

    tick=$((tick + 1))

    if ! mkdir "$lock_dir" 2>/dev/null; then
      printf 'AGENT_WECHAT_FAST_SKIP {"reason":"busy","contact":"%s","tick":%s}\n' "$escaped_contact" "$tick"
    else
      if [[ "$dry_run" == "1" ]] || capture_wechat_fast "$latest_path"; then
        failures=0
        {
          printf 'tick=%s\n' "$tick"
          printf 'contact=%s\n' "$contact"
          printf 'latest_path=%s\n' "$latest_path"
          printf 'updated_at=%s\n' "$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
          printf 'failures=%s\n' "$failures"
        } >"$state_dir/latest"
        printf 'AGENT_WECHAT_FAST_TICK {"contact":"%s","screenshot":"%s","tick":%s,"poll_seconds":%s}\n' \
          "$escaped_contact" "$latest_path" "$tick" "$poll_seconds"
      else
        failures=$((failures + 1))
        printf '%s\n' "$failures" >"$state_dir/failures"
        printf 'AGENT_WECHAT_FAST_ERROR {"contact":"%s","tick":%s,"failures":%s}\n' \
          "$escaped_contact" "$tick" "$failures"
      fi
      rmdir "$lock_dir"
    fi

    if (( max_ticks > 0 && tick >= max_ticks )); then
      break
    fi

    local sleep_seconds="$poll_seconds"
    if (( failures == 1 )); then
      sleep_seconds="$(max_int "$poll_seconds" 5)"
    elif (( failures >= 2 )); then
      sleep_seconds="$(max_int "$poll_seconds" 15)"
    fi
    sleep "$sleep_seconds"
  done
}

stop_monitor() {
  local state_dir="${WECHAT_MONITOR_STATE_DIR:-/tmp/wechat-monitor-state}"
  local pid_file="$state_dir/pid"

  mkdir -p "$state_dir"
  : >"$state_dir/stop_requested"

  if [[ -s "$pid_file" ]]; then
    local monitor_pid
    monitor_pid="$(<"$pid_file")"
    if [[ "$monitor_pid" =~ ^[0-9]+$ ]] && kill -0 "$monitor_pid" 2>/dev/null; then
      kill -TERM "$monitor_pid" 2>/dev/null || true
      printf 'AGENT_WECHAT_FAST_STOP_REQUESTED {"pid":%s}\n' "$monitor_pid"
      return 0
    else
      printf 'AGENT_WECHAT_FAST_STOPPED {"reason":"not-running"}\n'
    fi
  else
    printf 'AGENT_WECHAT_FAST_STOPPED {"reason":"no-pid"}\n'
  fi

  cleanup_monitor_state "$state_dir"
}

main() {
  local command="${1:-}"
  case "$command" in
    activate)
      activate_wechat
      ;;
    capture)
      [[ $# -eq 2 ]] || { usage >&2; exit 2; }
      capture_wechat "$2"
      ;;
    capture-fast)
      [[ $# -eq 2 ]] || { usage >&2; exit 2; }
      capture_wechat_fast "$2"
      ;;
    search)
      [[ $# -eq 2 ]] || { usage >&2; exit 2; }
      search_chat "$2"
      ;;
    send)
      [[ $# -eq 2 ]] || { usage >&2; exit 2; }
      send_message "$2"
      ;;
    search-send)
      [[ $# -eq 3 ]] || { usage >&2; exit 2; }
      search_chat "$2"
      send_message "$3"
      ;;
    monitor)
      [[ $# -eq 2 || $# -eq 3 ]] || { usage >&2; exit 2; }
      monitor_chat "$2" "${3:-}"
      ;;
    stop-monitor)
      [[ $# -eq 1 ]] || { usage >&2; exit 2; }
      stop_monitor
      ;;
    -h|--help|help|"")
      usage
      ;;
    *)
      usage >&2
      exit 2
      ;;
  esac
}

main "$@"
