#!/usr/bin/env python3
"""
把指定 Chrome 窗口的 DOM 几何与窗口截图绑定为同一份、可校验的原始样本。
"""

import argparse
import hashlib
import json
import os
import re
import struct
import subprocess
import time
from datetime import datetime, timezone
from importlib.resources import files
from pathlib import Path

from .dataset_lock import acquire_collection_locks, managed_dataset_root, release_locks
from .geometry import validate_capture_geometry

# 提取脚本随 Python 包分发，避免命令从不同工作目录启动时读到不同版本的选择器与遮挡规则。
JS = files("feed_card_dataset").joinpath("dom_extractor.js").read_text(encoding="utf-8")

# stem 会直接参与截图、元数据、临时文件和锁文件命名，因此只接受不含路径分隔符的安全字符。
STEM_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*$")


class PageExtractionError(RuntimeError):
    """
    页面脚本已正常执行，但当前页面状态无法提取卡片。
    """

    def __init__(self, details: dict):
        self.details = dict(details)
        self.code = str(self.details.get("code") or "UNKNOWN_PAGE_ERROR")
        rendered = ", ".join(f"{key}={self.details[key]}" for key in ("code", "message", "url", "readyState", "selector") if self.details.get(key) is not None)
        super().__init__(rendered or "页面提取失败")


# Chrome AppleScript 的窗口 ID 不能直接交给 screencapture；这段 Swift 枚举可截图的 CoreGraphics 窗口及其逻辑外框。
CG_WINDOWS_SWIFT = r"""
import CoreGraphics
import Foundation

let windows = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID)!
    as! [[String: Any]]
let rows = windows.compactMap { window -> [String: Any]? in
    guard
        (window[kCGWindowOwnerName as String] as? String) == "Google Chrome",
        (window[kCGWindowLayer as String] as? Int) == 0,
        let id = window[kCGWindowNumber as String] as? Int,
        let bounds = window[kCGWindowBounds as String] as? [String: Any],
        let x = bounds["X"] as? NSNumber,
        let y = bounds["Y"] as? NSNumber,
        let width = bounds["Width"] as? NSNumber,
        let height = bounds["Height"] as? NSNumber,
        width.doubleValue > 200,
        height.doubleValue > 200
    else { return nil }
    return [
        "id": id,
        "x": x.doubleValue,
        "y": y.doubleValue,
        "width": width.doubleValue,
        "height": height.doubleValue,
    ]
}
let data = try! JSONSerialization.data(withJSONObject: rows)
print(String(data: data, encoding: .utf8)!)
"""


def run_js(expected_hostname: str, browser_window_id: int) -> dict:
    """
    在指定 Chrome 窗口的活动标签页提取 DOM，并在执行前校验标签页主机。
    """
    script = """
on run argv
  set jsCode to item 1 of argv
  set expectedHost to item 2 of argv
  set expectedWindowId to item 3 of argv
  tell application "Google Chrome"
    repeat with windowIndex from 1 to count of windows
      set targetWindow to window windowIndex
      if (id of targetWindow as text) is expectedWindowId then
        set targetTab to active tab of targetWindow
        set tabURL to URL of targetTab
        if tabURL does not contain ("://" & expectedHost & "/") then
          error "Active tab host mismatch: " & tabURL
        end if
        set jsResult to execute targetTab javascript jsCode
        set index of targetWindow to 1
        return jsResult
      end if
    end repeat
    error "Chrome tab/window not found for host: " & expectedHost
  end tell
end run
"""
    try:
        result = subprocess.run(["osascript", "-", JS, expected_hostname, str(browser_window_id)], input=script, capture_output=True, text=True, check=True)
    except subprocess.CalledProcessError as error:
        raise RuntimeError(error.stderr.strip() or str(error)) from error
    payload = result.stdout.strip()
    if not payload or payload == "missing value":
        raise RuntimeError("页面提取脚本没有返回 JSON，请检查活动标签页和选择器")
    response = json.loads(payload)
    if not isinstance(response, dict) or "ok" not in response:
        # 兼容旧版提取脚本的直接元数据结果，便于升级期间单独调用 capture。
        return response
    if response["ok"]:
        return response["data"]
    error = response.get("error") or {}
    raise PageExtractionError(error)


def capture_window_id(meta: dict) -> int:
    """
    用 DOM 记录的 Chrome 外框匹配唯一的 CoreGraphics 窗口 ID；
    JavaScript 与 CoreGraphics 返回的都是屏幕逻辑坐标，
    允许 1pt 误差是为了容纳两套 API 的取整差异；
    若同尺寸窗口重叠而无法唯一匹配，宁可拒绝采集，
    也不能把一个页面的 DOM 配到另一个窗口的截图。
    """
    result = subprocess.run(["swift", "-e", CG_WINDOWS_SWIFT], capture_output=True, text=True, check=True)
    windows = json.loads(result.stdout)
    expected = (float(meta["screenX"]), float(meta["screenY"]), float(meta["outerWidth"]), float(meta["outerHeight"]))
    matches = [window for window in windows if all(abs(float(window[key]) - value) <= 1 for key, value in zip(("x", "y", "width", "height"), expected))]
    if len(matches) != 1:
        raise RuntimeError(f"Chrome 窗口外框 {expected} 匹配到 {len(matches)} 个截图窗口；" "请错开重叠的同尺寸窗口")
    return int(matches[0]["id"])


def capture(window_id: int, destination: Path) -> None:
    """
    按 CoreGraphics 窗口 ID 写入无阴影 PNG，保留完整浏览器外框。
    """
    subprocess.run(["screencapture", "-o", "-l", str(window_id), str(destination)], check=True)


def png_size(path: Path) -> tuple[int, int]:
    """
    从 PNG 的 IHDR 读取设备像素尺寸，同时拒绝签名或首个关键块异常的文件。
    """
    header = path.read_bytes()[:24]
    if header[:8] != b"\x89PNG\r\n\x1a\n" or header[12:16] != b"IHDR":
        raise ValueError(f"{path.name}: 不是有效 PNG")
    return struct.unpack(">II", header[16:24])


def same(before: dict, after: dict) -> bool:
    """
    判断截图前后的页面身份、视口和有序卡片几何是否仍属同一稳定状态；
    页面身份与主题必须完全一致，滚动、窗口和视口参数使用各自的小容差；
    每张卡片的完整框和可见框允许小于 1 CSS px 的渲染抖动；
    卡片数量、顺序或截断状态变化都会使本次截图失效。
    """
    if any(before.get(key) != after.get(key) for key in ("url", "hostname", "theme", "themeBackground")):
        return False
    if any(abs(float(before[key]) - float(after[key])) >= tolerance for key, tolerance in (("scrollY", 0.01), ("dpr", 1e-6), ("vw", 0.01), ("vh", 0.01), ("screenX", 0.01), ("screenY", 0.01), ("outerWidth", 0.01), ("outerHeight", 0.01))):
        return False
    if len(before["cards"]) != len(after["cards"]):
        return False
    return all(card_before["truncated"] == card_after["truncated"] and all(max(abs(float(a) - float(b)) for a, b in zip(card_before[key], card_after[key])) < 1.0 for key in ("css", "visibleCss")) for card_before, card_after in zip(before["cards"], after["cards"]))


def collect_one(browser_window_id: int, stem: str, out_dir: Path, settle_seconds: float = 0.8, expected_hostname: str = "", browser_ui_height: float = 87) -> bool:
    """
    采集一组同 stem 的 PNG 与 JSON，只有截图前后 DOM 稳定时才提交；
    同名排他锁阻止两个进程同时生产同一样本；
    截图后再次读取 DOM 并重新解析窗口 ID，
    可同时发现懒加载引起的布局漂移和截图目标切换；
    状态不稳定时删除 PNG 并返回 False，供批量采集器重试；
    其他异常也清理未完成文件；
    元数据经临时文件原子替换，避免下游看到半写入 JSON。
    """
    if not STEM_RE.fullmatch(stem):
        raise ValueError("stem 只能包含字母、数字、点、下划线和连字符")
    if not expected_hostname:
        raise ValueError("必须提供 expected_hostname")
    if settle_seconds < 0 or browser_ui_height <= 0:
        raise ValueError("等待时间不能为负，浏览器界面高度必须大于 0")

    out_dir.mkdir(parents=True, exist_ok=True)
    shot_path = out_dir / f"{stem}.png"
    meta_path = out_dir / f"{stem}.json"
    lock_path = out_dir / f".{stem}.lock"
    temporary = out_dir / f".{stem}.{os.getpid()}.json.tmp"
    try:
        descriptor = os.open(lock_path, os.O_CREAT | os.O_EXCL | os.O_WRONLY)
        os.close(descriptor)
    except FileExistsError as error:
        raise FileExistsError(f"同名采集正在执行: {stem}") from error

    try:
        if shot_path.exists() or meta_path.exists():
            raise FileExistsError(f"拒绝覆盖已有采集: {stem}")

        time.sleep(settle_seconds)
        # DOM 双读分别包围窗口截图；只有两次快照和物理窗口都一致，before 才能作为截图标签来源。
        before = run_js(expected_hostname, browser_window_id)
        if before["hostname"] != expected_hostname:
            raise ValueError(f"当前页面是 {before['hostname']}，预期是 {expected_hostname}")
        window_id = capture_window_id(before)
        capture(window_id, shot_path)
        after = run_js(expected_hostname, browser_window_id)
        if window_id != capture_window_id(after) or not same(before, after):
            shot_path.unlink(missing_ok=True)
            return False

        shot_w, shot_h = png_size(shot_path)
        # screenScale 是窗口逻辑点到截图设备像素的比例；dpr 还包含页面缩放，二者相除才是浏览器缩放。
        screen_scale = shot_w / float(before["outerWidth"])
        before["capture"] = {"browser": "Google Chrome", "windowId": window_id, "browserWindowId": browser_window_id, "browserUiHeight": browser_ui_height, "screenScale": screen_scale, "browserZoomPercent": round(float(before["dpr"]) / screen_scale * 100), "shotSize": [shot_w, shot_h], "shotSha256": hashlib.sha256(shot_path.read_bytes()).hexdigest(), "capturedAt": datetime.now(timezone.utc).isoformat()}
        validate_capture_geometry(shot_w, shot_h, before, shot_path.name, browser_ui_height)
        # PNG 已完整落盘且几何校验通过后才发布 JSON，使同 stem 文件对不会暴露未校验的元数据。
        temporary.write_text(json.dumps(before, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        temporary.replace(meta_path)
        return True
    except Exception:
        shot_path.unlink(missing_ok=True)
        temporary.unlink(missing_ok=True)
        raise
    finally:
        lock_path.unlink(missing_ok=True)


def main() -> int:
    """
    运行单样本调试入口，并在标准数据集目录内复用批量采集锁。
    """
    parser = argparse.ArgumentParser(description="采集当前浏览器窗口及同步 DOM 卡片框")
    parser.add_argument("browser_window_id", type=int, help="Chrome 窗口 ID")
    parser.add_argument("stem")
    parser.add_argument("out_dir", type=Path)
    parser.add_argument("--settle-seconds", type=float, default=0.8)
    parser.add_argument("--expect-host", required=True, help="必须和当前标签页 hostname 完全一致")
    parser.add_argument("--browser-ui-height", type=float, default=87, help="Chrome 顶部界面逻辑高度；默认 87pt")
    args = parser.parse_args()

    root = managed_dataset_root(args.out_dir)
    lock_handles = acquire_collection_locks(root, args.browser_window_id) if root is not None else []
    try:
        ok = collect_one(args.browser_window_id, args.stem, args.out_dir, args.settle_seconds, args.expect_host, args.browser_ui_height)
    finally:
        release_locks(lock_handles)
    print("ok" if ok else "retry")
    return 0 if ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
