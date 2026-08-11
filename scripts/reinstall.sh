#!/usr/bin/env bash
# Clean old local installs, build, install to /Applications, reset TCC, launch, open Screen Recording settings.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
XCODEPROJ="${REPO_ROOT}/macosApp/MeactShotNote/MeactShotNote.xcodeproj"
DERIVED="/tmp/MeactShotNoteBuild"
APP_NAME="MeactShotNote"
DEBUG_APP_NAME="MeactShotNote Debug"
BUNDLE_ID="dev.meact.MeactShotNote"
INSTALL_PATH="/Applications/${APP_NAME}.app"
BUILT_APP="${DERIVED}/Build/Products/Debug/${APP_NAME}.app"
RESET_SCRIPT="${REPO_ROOT}/scripts/reset-permissions.sh"
XCODE_DERIVED_ROOT="${HOME}/Library/Developer/Xcode/DerivedData"

OPEN_SETTINGS=true
CLEAN_XCODE_DEBUG_APPS=true
CLEAN_BUILD_DIR=true
AUTO_REGION_LOGS="on"
AUTO_REGION_LOGS_SET=0

# 这是本地开发用的一键重装脚本。固定安装到同一个 app 路径，
# 避免 macOS TCC/屏幕录制权限把不同 Debug 副本当成不同应用。
usage() {
  cat <<'EOF'
Usage: scripts/reinstall.sh [options]

Clean old MeactShotNote installs, build MeactShotNote, copy to /Applications, reset macOS permissions, launch.

Order:
  1. Quit running app/debug app
  2. Remove old /Applications copies and prior /tmp build output
  3. Remove this project's Xcode DerivedData Debug app copies (prevents Spotlight duplicates)
  4. xcodebuild (Debug → /tmp/MeactShotNoteBuild, product name forced to MeactShotNote)
  5. Install to /Applications/MeactShotNote.app
  6. Write AutoRegionDiagnosticsEnabled from --auto-region-logs
  7. Clear quarantine (xattr -cr)
  8. Reset TCC + launch + open Screen Recording settings

Options:
  --auto-region-logs on|off  Enable auto-region diagnostics (default: on)
  --no-open-settings         Skip opening System Settings → Screen Recording
  --keep-xcode-debug-apps    Do not delete Xcode DerivedData Debug app copies
  --keep-build-dir           Keep /tmp/MeactShotNoteBuild after install
  -h, --help                 Show this help

After run: manually enable MeactShotNote in the Screen Recording pane (macOS requires user click).
EOF
}

die() { printf '[reinstall] ERROR: %s\n' "$1" >&2; exit 1; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --auto-region-logs)
      [[ $# -ge 2 ]] || die "--auto-region-logs requires on|off"
      case "$2" in
        on|off) ;;
        *) die "--auto-region-logs must be on|off (got: $2)" ;;
      esac
      if [[ "$AUTO_REGION_LOGS_SET" -eq 1 && "$AUTO_REGION_LOGS" != "$2" ]]; then
        die "Conflicting --auto-region-logs values: $AUTO_REGION_LOGS and $2"
      fi
      AUTO_REGION_LOGS="$2"
      AUTO_REGION_LOGS_SET=1
      shift 2
      ;;
    --no-open-settings)
      OPEN_SETTINGS=false
      shift
      ;;
    --keep-xcode-debug-apps)
      CLEAN_XCODE_DEBUG_APPS=false
      shift
      ;;
    --keep-build-dir)
      CLEAN_BUILD_DIR=false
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

log() { printf '[reinstall] %s\n' "$1"; }

set_auto_region_diagnostics_flag() {
  local app="$1"
  local mode="$2"
  local plist="$app/Contents/Info.plist"
  local bool_value
  local ent_tmp
  case "$mode" in
    on) bool_value="true" ;;
    off) bool_value="false" ;;
    *) die "Internal error: unexpected auto-region-logs value: $mode" ;;
  esac
  [[ -f "$plist" ]] || die "Info.plist not found: $plist"

  # 修改 Info.plist 会使现有代码签名失效；沙盒 App 随后会在启动时 SIGTRAP。
  # 先导出 entitlements，写标记后再 ad-hoc 重签。
  ent_tmp="$(mktemp -t meact-entitlements.XXXXXX)"
  # codesign 的 ":" 前缀表示把 entitlements 写到该路径
  codesign -d --entitlements ":${ent_tmp}" "$app" >/dev/null 2>&1 || true

  /usr/libexec/PlistBuddy -c "Delete :AutoRegionDiagnosticsEnabled" "$plist" >/dev/null 2>&1 || true
  /usr/libexec/PlistBuddy -c "Add :AutoRegionDiagnosticsEnabled bool $bool_value" "$plist" \
    || die "Failed to write AutoRegionDiagnosticsEnabled=$bool_value"

  if [[ -s "$ent_tmp" ]]; then
    codesign --force --deep --sign - --entitlements "$ent_tmp" "$app" \
      || die "Failed to re-sign app after Info.plist update"
  else
    codesign --force --deep --sign - "$app" \
      || die "Failed to re-sign app after Info.plist update"
  fi
  rm -f "$ent_tmp"

  local raw
  raw="$(plutil -extract AutoRegionDiagnosticsEnabled raw "$plist")"
  case "$mode:$raw" in
    on:true|off:false) ;;
    *) die "AutoRegionDiagnosticsEnabled mismatch after write: mode=$mode raw=$raw" ;;
  esac
  codesign --verify --deep --strict "$app" >/dev/null \
    || die "Code signature invalid after re-sign: $app"
}

remove_path_if_exists() {
  local path="$1"
  if [[ -e "${path}" ]]; then
    log "Removing ${path}..."
    rm -rf "${path}"
  fi
}

clean_xcode_debug_apps() {
  [[ "${CLEAN_XCODE_DEBUG_APPS}" == true ]] || return 0
  [[ -d "${XCODE_DERIVED_ROOT}" ]] || return 0

  # Xcode 的 Run 按钮会在 DerivedData 留下 Debug app。
  # 删除这些副本，避免 Spotlight 和权限列表里出现重复的 MeactShotNote。
  log "Removing Xcode DerivedData Debug app copies for this project..."
  while IFS= read -r -d '' app_path; do
    remove_path_if_exists "${app_path}"
  done < <(
    find "${XCODE_DERIVED_ROOT}" \
      \( -path "*/MeactShotNote-*/Build/Products/Debug/${APP_NAME}.app" -o \
      -path "*/MeactShotNote-*/Build/Products/Debug/${DEBUG_APP_NAME}.app" \) \
      -print0 2>/dev/null
  )
}

# 1. Quit (before replacing /Applications copy)
log "Quitting ${APP_NAME}..."
pkill -x "${APP_NAME}" 2>/dev/null || true
pkill -x "${DEBUG_APP_NAME}" 2>/dev/null || true
sleep 0.5

# 2. Remove old install/build copies
remove_path_if_exists "${INSTALL_PATH}"
remove_path_if_exists "/Applications/${DEBUG_APP_NAME}.app"
remove_path_if_exists "${DERIVED}"
clean_xcode_debug_apps

# 3. Build. The project Debug product is named "MeactShotNote Debug" for Xcode search clarity;
# reinstall forces the installed app back to the production name.
log "Building Debug app (auto-region-logs=${AUTO_REGION_LOGS})..."
# 固定 bundle 路径和显示名，方便 macOS 权限记录稳定识别。
xcodebuild -project "${XCODEPROJ}" -scheme MeactShotNote -configuration Debug \
  -derivedDataPath "${DERIVED}" \
  PRODUCT_NAME="${APP_NAME}" \
  INFOPLIST_KEY_CFBundleDisplayName="${APP_NAME}" \
  "INFOPLIST_KEY_AutoRegionDiagnosticsEnabled=$([[ "$AUTO_REGION_LOGS" == on ]] && echo YES || echo NO)" \
  build

if [[ ! -d "${BUILT_APP}" ]]; then
  echo "[reinstall] ERROR: Build output not found: ${BUILT_APP}" >&2
  exit 1
fi

# 4. Install
log "Installing to ${INSTALL_PATH}..."
ditto "${BUILT_APP}" "${INSTALL_PATH}"

# 5. Write diagnostics flag (INFOPLIST_KEY 对自定义键不一定生效，安装后强制写入)
log "Setting AutoRegionDiagnosticsEnabled=${AUTO_REGION_LOGS}..."
set_auto_region_diagnostics_flag "${INSTALL_PATH}" "${AUTO_REGION_LOGS}"

# 6. Clear quarantine (unsigned / local dev builds)
log "Clearing quarantine attributes..."
xattr -cr "${INSTALL_PATH}"

# 7. Remove /tmp build output so Spotlight has only the installed app.
if [[ "${CLEAN_BUILD_DIR}" == true ]]; then
  remove_path_if_exists "${DERIVED}"
fi

# 8. Reset permissions, launch, open settings (delegate to skill script)
if [[ ! -x "${RESET_SCRIPT}" ]]; then
  chmod +x "${RESET_SCRIPT}"
fi

RESET_ARGS=(--launch "${INSTALL_PATH}")
if [[ "${OPEN_SETTINGS}" == false ]]; then
  RESET_ARGS+=(--no-open-settings)
fi

log "Resetting permissions and launching..."
log "Auto-region logs: ${AUTO_REGION_LOGS}"
# 用 exec 交给权限脚本，让它的最终输出和退出码成为本脚本的结果。
exec "${RESET_SCRIPT}" "${RESET_ARGS[@]}"
