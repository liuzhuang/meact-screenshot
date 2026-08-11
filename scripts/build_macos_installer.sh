#!/usr/bin/env bash
# Build DMG from an existing .app (no notarization).
set -euo pipefail

usage() {
  cat <<'EOF'
Usage:
  scripts/build_macos_installer.sh --app "/path/to/App.app" [options]

Options:
  --app <path>         .app 路径（必填）
  --out-dir <path>     输出目录（默认 ./dist/macos-release）
  --volume-name <name> DMG 卷名（默认与应用名相同）
  -h, --help           显示帮助
EOF
}

log() { printf '[INFO] %s\n' "$1"; }
die() { printf '[ERROR] %s\n' "$1" >&2; exit 1; }

APP_PATH=""
OUT_DIR="./dist/macos-release"
VOLUME_NAME=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --app) APP_PATH="${2:-}"; shift 2 ;;
    --out-dir) OUT_DIR="${2:-}"; shift 2 ;;
    --volume-name) VOLUME_NAME="${2:-}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) die "Unknown argument: $1" ;;
  esac
done

[[ -n "$APP_PATH" ]] || die "--app is required"
[[ -d "$APP_PATH" ]] || die "App not found: $APP_PATH"
[[ "$APP_PATH" == *.app ]] || die "--app must point to a .app bundle"

APP_ABS_PATH="$(cd "$(dirname "$APP_PATH")" && pwd)/$(basename "$APP_PATH")"
APP_NAME="$(basename "$APP_ABS_PATH" .app)"
VOLUME_NAME="${VOLUME_NAME:-$APP_NAME}"

mkdir -p "$OUT_DIR"
OUT_DIR_ABS="$(cd "$OUT_DIR" && pwd)"
DMG_PATH="$OUT_DIR_ABS/${APP_NAME}.dmg"
SHA_PATH="$OUT_DIR_ABS/${APP_NAME}.dmg.sha256"

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/${APP_NAME}-dmg-XXXXXX")"
DMG_SRC="$WORK_DIR/dmg-src"
mkdir -p "$DMG_SRC"
cp -R "$APP_ABS_PATH" "$DMG_SRC/"
ln -s /Applications "$DMG_SRC/Applications"

log "Building DMG..."
rm -f "$DMG_PATH"
hdiutil create -volname "$VOLUME_NAME" -srcfolder "$DMG_SRC" -ov -format UDZO "$DMG_PATH" >/dev/null
rm -rf "$WORK_DIR"

log "SHA256..."
(cd "$OUT_DIR_ABS" && shasum -a 256 "${APP_NAME}.dmg" >"${APP_NAME}.dmg.sha256")

printf 'DMG: %s\n' "$DMG_PATH"
printf 'SHA: %s\n' "$SHA_PATH"
