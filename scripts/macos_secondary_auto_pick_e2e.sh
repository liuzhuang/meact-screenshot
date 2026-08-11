#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
RUN_DIR="${RUN_DIR:-/tmp/note-screenshot-secondary-e2e}"
APP_PATH="${APP_PATH:-/Applications/MeactShotNote.app}"
APP_NAME="${APP_NAME:-MeactShotNote}"

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || {
    echo "Missing command: $1"
    exit 1
  }
}

secondary_frame() {
  swift - <<'SWIFT'
import AppKit
let mainID = NSScreen.main?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
guard let screen = NSScreen.screens.first(where: {
    ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) != mainID
}) else {
    exit(3)
}
let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? 0
print("\(id)\t\(screen.frame.minX)\t\(screen.frame.minY)\t\(screen.frame.width)\t\(screen.frame.height)")
SWIFT
}

write_fixture() {
  cat >"$RUN_DIR/secondary-auto-pick.html" <<'HTML'
<!doctype html>
<meta charset="utf-8">
<title>MeactShotNote 副屏自动拾取 E2E</title>
<style>
  body { margin: 0; font: 16px -apple-system, BlinkMacSystemFont, "PingFang SC", sans-serif; background: #f5f6f8; color: #202124; }
  .chrome { height: 72px; background: #fff; border-bottom: 1px solid #ddd; display: flex; align-items: center; gap: 18px; padding: 0 64px; }
  .logo { font-weight: 700; color: #2b66d9; font-size: 28px; }
  .search { width: 720px; border: 2px solid #4d7cff; border-radius: 10px; padding: 12px 18px; color: #333; }
  .page { display: grid; grid-template-columns: 760px 360px; gap: 72px; margin: 42px 0 0 360px; }
  .result { background: #fff; border-radius: 10px; padding: 22px 26px; box-shadow: 0 1px 0 rgba(0,0,0,.08); }
  h1 { margin: 0 0 14px; font-size: 22px; color: #2447a8; }
  p { line-height: 1.75; margin: 0 0 18px; }
  .hero { width: 420px; height: 220px; border-radius: 8px; background: linear-gradient(135deg, #8bb7d7, #23485f); margin: 18px 0; }
  .link { color: #c33; font-weight: 600; }
  .side { padding-top: 10px; color: #566; line-height: 2; }
</style>
<div class="chrome">
  <div class="logo">Baidu</div>
  <div class="search">加快高水平科技自立自强</div>
</div>
<main class="page">
  <section>
    <article class="result">
      <h1>阴和俊：加快推进高水平科技自立自强 奋力建设科技强国</h1>
      <p>科技是国家强盛之基，创新是民族进步之魂。坚持把科技创新摆在核心位置，面向世界科技前沿、面向经济主战场、面向国家重大需求。</p>
      <div class="hero"></div>
      <p><span class="link">加快建设科技强国，实现高水平科技自立自强</span>，需要持续强化基础研究、关键核心技术攻关和高水平人才队伍建设。</p>
      <p>新华社 · 2025 年 4 月 1 日 · 党建机关</p>
    </article>
  </section>
  <aside class="side">
    <strong>相关搜索</strong><br>
    新兴产业项目都有哪些<br>
    中国未来发展论文3000字<br>
    未来十年产业发展的机遇与挑战
  </aside>
</main>
HTML
}

position_chrome() {
  local url="$1" left="$2" top="$3" right="$4" bottom="$5"
  osascript - "$url" "$left" "$top" "$right" "$bottom" <<'APPLESCRIPT'
on run argv
  set targetURL to item 1 of argv
  set leftX to (item 2 of argv) as integer
  set topY to (item 3 of argv) as integer
  set rightX to (item 4 of argv) as integer
  set bottomY to (item 5 of argv) as integer
  tell application "Google Chrome"
    activate
    set testWindow to make new window
    set bounds of testWindow to {leftX, topY, rightX, bottomY}
    set URL of active tab of testWindow to targetURL
    set index of testWindow to 1
  end tell
end run
APPLESCRIPT
}

detect_candidate() {
  python3 - "$1" <<'PY'
from PIL import Image
import sys

path = sys.argv[1]
image = Image.open(path).convert("RGB")
pixels = image.load()
mask = []
for y in range(image.height):
    row = []
    for x in range(image.width):
        r, g, b = pixels[x, y]
        row.append(r >= 210 and 70 <= g <= 170 and b <= 120 and r - g >= 55)
    mask.append(row)

row_counts = [sum(row) for row in mask]
col_counts = [sum(mask[y][x] for y in range(image.height)) for x in range(image.width)]
candidate_rows = [i for i, count in enumerate(row_counts) if count >= 180]
candidate_cols = [i for i, count in enumerate(col_counts) if count >= 120]

if len(candidate_rows) < 2 or len(candidate_cols) < 2:
    print("No candidate border lines found")
    sys.exit(10)

left, right = min(candidate_cols), max(candidate_cols)
top, bottom = min(candidate_rows), max(candidate_rows)
width = right - left + 1
height = bottom - top + 1
print(f"candidate_border={left},{top},{width},{height}")

if width < 520 or height < 220:
    print("Candidate is too small; likely picked an image/media fragment")
    sys.exit(11)

if top > image.height * 0.55:
    print("Candidate is too low on the page")
    sys.exit(12)
PY
}

main() {
  require_cmd swift
  require_cmd osascript
  require_cmd screencapture
  require_cmd python3

  rm -rf "$RUN_DIR"
  mkdir -p "$RUN_DIR"

  local frame
  if ! frame="$(secondary_frame)"; then
    echo "No secondary display found"
    exit 3
  fi
  IFS=$'\t' read -r display_id screen_x _screen_y screen_w _screen_h <<<"$frame"
  echo "Secondary display: id=$display_id frame=$frame"

  write_fixture
  local fixture_url="file://$RUN_DIR/secondary-auto-pick.html"
  local left right top bottom
  left="$(python3 - <<PY
print(int(float("$screen_x") + 80))
PY
)"
  right="$(python3 - <<PY
print(int(float("$screen_x") + min(float("$screen_w") - 80, 1680)))
PY
)"
  top=80
  bottom=1180

  echo "Positioning Chrome on secondary display..."
  position_chrome "$fixture_url" "$left" "$top" "$right" "$bottom"
  sleep 1.5

  test -d "$APP_PATH" || {
    echo "App not found: $APP_PATH"
    echo "Set APP_PATH to an installed MeactShotNote.app that already has Screen Recording permission."
    exit 1
  }

  osascript -e "tell application \"$APP_NAME\" to quit" >/dev/null 2>&1 || true
  echo "Launching $APP_PATH with E2E auto-pick trigger..."
  open -g -n "$APP_PATH" --args --e2e-auto-pick-after-launch
  sleep 4

  local overlay="$RUN_DIR/secondary-overlay.png"
  screencapture -x -D "$display_id" "$overlay"
  echo "Overlay screenshot: $overlay"
  detect_candidate "$overlay"
  echo "secondary auto-pick e2e passed"
}

main "$@"
