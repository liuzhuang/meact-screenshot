#!/usr/bin/env bash
# Release build + DMG (unsigned, no notarization).
set -euo pipefail

die() { printf '[ERROR] %s\n' "$1" >&2; exit 1; }
log() { printf '[INFO] %s\n' "$1" >&2; }

find_repo_root() {
  local dir="$PWD"
  while [[ "$dir" != "/" ]]; do
    if [[ -f "$dir/scripts/build_macos_installer.sh" ]]; then
      printf '%s' "$dir"
      return 0
    fi
    dir="$(dirname "$dir")"
  done
  die "Run from repository root"
}

auto_region_logs_to_plist_bool() {
  case "$1" in
    on) printf 'YES' ;;
    off) printf 'NO' ;;
    *) die "Internal error: unexpected auto-region-logs value: $1" ;;
  esac
}

verify_auto_region_diagnostics_flag() {
  local app="$1"
  local expected_mode="$2"
  local plist="$app/Contents/Info.plist"
  [[ -f "$plist" ]] || die "Info.plist not found: $plist"

  local raw
  if ! raw="$(plutil -extract AutoRegionDiagnosticsEnabled raw "$plist" 2>/dev/null)"; then
    die "App missing AutoRegionDiagnosticsEnabled (required Boolean). Refusing to package ambiguous mode."
  fi

  local expected_bool
  expected_bool="$(auto_region_logs_to_plist_bool "$expected_mode")"
  # plutil raw for boolean prints "true"/"false"
  local normalized
  case "$raw" in
    true|TRUE|YES|1) normalized="YES" ;;
    false|FALSE|NO|0) normalized="NO" ;;
    *) die "AutoRegionDiagnosticsEnabled has non-Boolean value: $raw" ;;
  esac

  [[ "$normalized" == "$expected_bool" ]] || die \
    "AutoRegionDiagnosticsEnabled mismatch: app=$normalized expected=$expected_bool (mode=$expected_mode)"
}

# Xcode 对自定义 INFOPLIST_KEY 不一定写入最终 Info.plist；打包时强制落到 App 内。
# 修改 Info.plist 后必须重签，否则沙盒 App 启动会 SIGTRAP。
set_auto_region_diagnostics_flag() {
  local app="$1"
  local mode="$2"
  local plist="$app/Contents/Info.plist"
  local bool_value
  local ent_tmp
  case "$mode" in
    on) bool_value="true" ;;
    off) bool_value="false" ;;
    *) die "Internal error: unexpected mode $mode" ;;
  esac
  [[ -f "$plist" ]] || die "Info.plist not found: $plist"

  ent_tmp="$(mktemp -t meact-entitlements.XXXXXX)"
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

  codesign --verify --deep --strict "$app" >/dev/null \
    || die "Code signature invalid after re-sign: $app"
}

build_release_app() {
  local derived="$1"
  local auto_region_flag="$2"
  log "Building Release ${RELEASE_PRODUCT_NAME} (auto-region-logs=${AUTO_REGION_LOGS})..."
  xcodebuild \
    -project "$REPO_ROOT/macosApp/MeactShotNote/MeactShotNote.xcodeproj" \
    -scheme MeactShotNote \
    -configuration Release \
    -derivedDataPath "$derived" \
    -arch arm64 \
    -quiet \
    PRODUCT_NAME="$RELEASE_PRODUCT_NAME" \
    INFOPLIST_KEY_CFBundleDisplayName="$RELEASE_PRODUCT_NAME" \
    "INFOPLIST_KEY_AutoRegionDiagnosticsEnabled=${auto_region_flag}" \
    CODE_SIGN_IDENTITY="-" \
    CODE_SIGNING_REQUIRED=NO \
    CODE_SIGNING_ALLOWED=NO
  local app="$derived/Build/Products/Release/${RELEASE_PRODUCT_NAME}.app"
  [[ -d "$app" ]] || die "Release build failed: $app"
  printf '%s' "$app"
}

REPO_ROOT="$(find_repo_root)"
ENV_FILE="$REPO_ROOT/macos-release.env"
INSTALLER="$REPO_ROOT/scripts/build_macos_installer.sh"
RELEASE_PRODUCT_NAME="${RELEASE_PRODUCT_NAME:-MeactShotNote}"

RELEASE_APP_PATH=""
OUT_DIR="./dist/macos-release"
DO_BUILD=0
AUTO_REGION_LOGS="on"
AUTO_REGION_LOGS_SET=0

if [[ -f "$ENV_FILE" ]]; then
  # shellcheck disable=SC1090
  set -a
  source "$ENV_FILE"
  set +a
fi

RELEASE_APP_PATH="${RELEASE_APP_PATH:-${APP_PATH:-}}"
OUT_DIR="${OUT_DIR:-${RELEASE_OUT_DIR:-./dist/macos-release}}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --app) RELEASE_APP_PATH="${2:-}"; shift 2 ;;
    --out-dir) OUT_DIR="${2:-}"; shift 2 ;;
    --product-name) RELEASE_PRODUCT_NAME="${2:-}"; shift 2 ;;
    --build) DO_BUILD=1; shift ;;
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
    -h|--help)
      echo "Usage: package-release.sh [--build] [--app PATH] [--out-dir DIR] [--product-name NAME] [--auto-region-logs on|off]"
      echo "  --auto-region-logs  Enable auto-region diagnostics in the packaged app (default: on)."
      echo "                      Formal user packages must pass --auto-region-logs off."
      exit 0
      ;;
    *) die "Unknown argument: $1" ;;
  esac
done

[[ -n "$RELEASE_PRODUCT_NAME" ]] || die "--product-name cannot be empty"
case "$AUTO_REGION_LOGS" in
  on|off) ;;
  *) die "--auto-region-logs must be on|off" ;;
esac

AUTO_REGION_PLIST_BOOL="$(auto_region_logs_to_plist_bool "$AUTO_REGION_LOGS")"
DEFAULT_DERIVED="/tmp/MeactShotNoteReleaseBuild-autoregion-${AUTO_REGION_LOGS}"

if [[ -n "$RELEASE_APP_PATH" && "$DO_BUILD" -eq 0 ]]; then
  [[ -d "$RELEASE_APP_PATH" ]] || die "App not found: $RELEASE_APP_PATH"
  verify_auto_region_diagnostics_flag "$RELEASE_APP_PATH" "$AUTO_REGION_LOGS"
elif [[ "$DO_BUILD" -eq 1 || -z "$RELEASE_APP_PATH" ]]; then
  if [[ "$DO_BUILD" -eq 0 && -d "$DEFAULT_DERIVED/Build/Products/Release/${RELEASE_PRODUCT_NAME}.app" ]]; then
    RELEASE_APP_PATH="$DEFAULT_DERIVED/Build/Products/Release/${RELEASE_PRODUCT_NAME}.app"
    log "Using existing Release build at $DEFAULT_DERIVED"
  else
    RELEASE_APP_PATH="$(build_release_app "$DEFAULT_DERIVED" "$AUTO_REGION_PLIST_BOOL")"
  fi
  # 自行构建路径：写入并校验内嵌标记。--app 路径只校验、不修改。
  set_auto_region_diagnostics_flag "$RELEASE_APP_PATH" "$AUTO_REGION_LOGS"
  verify_auto_region_diagnostics_flag "$RELEASE_APP_PATH" "$AUTO_REGION_LOGS"
fi

[[ -d "$RELEASE_APP_PATH" ]] || die "App not found: $RELEASE_APP_PATH"
verify_auto_region_diagnostics_flag "$RELEASE_APP_PATH" "$AUTO_REGION_LOGS"

chmod +x "$INSTALLER" 2>/dev/null || true
cd "$REPO_ROOT"
"$INSTALLER" --app "$RELEASE_APP_PATH" --out-dir "$OUT_DIR"

APP_NAME="$(basename "$RELEASE_APP_PATH" .app)"
OUT_ABS="$(cd "$OUT_DIR" && pwd)"
printf '\n========== 打包完成 ==========\n'
printf 'DMG: %s/%s.dmg\n' "$OUT_ABS" "$APP_NAME"
printf 'SHA: %s/%s.dmg.sha256\n' "$OUT_ABS" "$APP_NAME"
printf 'Auto-region logs: %s\n' "$AUTO_REGION_LOGS"
printf '==============================\n'
