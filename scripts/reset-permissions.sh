#!/usr/bin/env bash
# Reset macOS TCC permissions for MeactShotNote (dev.meact.MeactShotNote).
set -euo pipefail

BUNDLE_ID="dev.meact.MeactShotNote"
APP_NAME="MeactShotNote"
DEBUG_APP_NAME="MeactShotNote Debug"

usage() {
  cat <<'EOF'
Usage: reset-permissions.sh [options]

Options:
  --launch <path>     Open .app after reset (e.g. Debug build path)
  --build             Build Debug app to /tmp/MeactShotNoteBuild, then launch
  --open-settings     Open System Settings → Screen Recording (default with --launch/--build)
  --no-open-settings  Skip opening System Settings
  -h, --help          Show this help

Examples:
  ./reset-permissions.sh
  ./reset-permissions.sh --launch "/tmp/MeactShotNoteBuild/Build/Products/Debug/MeactShotNote Debug.app"
  ./reset-permissions.sh --build
  ./reset-permissions.sh --open-settings
EOF
}

open_screen_recording_settings() {
  echo "[reset-permissions] Opening System Settings → Screen Recording..."
  # Ventura+ (System Settings)
  if open "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ScreenCapture" 2>/dev/null; then
    return 0
  fi
  # Legacy (System Preferences)
  open "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
}

LAUNCH_APP=""
DO_BUILD=false
OPEN_SETTINGS="auto"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --launch)
      LAUNCH_APP="${2:?--launch requires a path}"
      shift 2
      ;;
    --build)
      DO_BUILD=true
      shift
      ;;
    --open-settings)
      OPEN_SETTINGS=true
      shift
      ;;
    --no-open-settings)
      OPEN_SETTINGS=false
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

echo "[reset-permissions] Quitting ${APP_NAME}..."
pkill -x "${APP_NAME}" 2>/dev/null || true
pkill -x "${DEBUG_APP_NAME}" 2>/dev/null || true
sleep 0.5

echo "[reset-permissions] Resetting TCC for ${BUNDLE_ID}..."
if ! tccutil reset All "${BUNDLE_ID}"; then
  echo "[reset-permissions] WARN: tccutil failed (may need Full Disk Access for Terminal/Cursor)" >&2
  exit 1
fi

if [[ "${DO_BUILD}" == true ]]; then
  REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
  XCODEPROJ="${REPO_ROOT}/macosApp/MeactShotNote/MeactShotNote.xcodeproj"
  DERIVED="/tmp/MeactShotNoteBuild"
  echo "[reset-permissions] Building Debug app..."
  xcodebuild -project "${XCODEPROJ}" -scheme MeactShotNote -configuration Debug \
    -derivedDataPath "${DERIVED}" build >/dev/null
  LAUNCH_APP="${DERIVED}/Build/Products/Debug/${DEBUG_APP_NAME}.app"
fi

if [[ -n "${LAUNCH_APP}" ]]; then
  if [[ ! -d "${LAUNCH_APP}" ]]; then
    echo "[reset-permissions] ERROR: App not found: ${LAUNCH_APP}" >&2
    exit 1
  fi
  echo "[reset-permissions] Launching ${LAUNCH_APP}..."
  open "${LAUNCH_APP}" --args --show-screen-permission-help
fi

# Default: open settings when we launched an app (user still must toggle checkbox manually)
if [[ "${OPEN_SETTINGS}" == "auto" && -n "${LAUNCH_APP}" ]]; then
  # app 启动参数会弹出权限引导并打开系统设置，这里不要再抢一次前台。
  OPEN_SETTINGS=false
elif [[ "${OPEN_SETTINGS}" == "auto" ]]; then
  OPEN_SETTINGS=false
fi

if [[ "${OPEN_SETTINGS}" == true ]]; then
  sleep 0.5
  open_screen_recording_settings
fi

cat <<EOF

[reset-permissions] Done.

macOS limitation: the Screen Recording checkbox cannot be toggled programmatically (TCC).
Automated: quit app → tccutil reset → (optional) build/launch → open Settings pane.
Manual: in the opened Screen Recording pane, enable MeactShotNote; if macOS asks to quit and reopen, the app will relaunch itself.

Tip: after enabling, trigger screenshot once in the app to confirm access.

EOF
