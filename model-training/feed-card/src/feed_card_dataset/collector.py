#!/usr/bin/env python3
"""
编排 Chrome 页面采集，并把有效截图写成可训练、可审核的数据集样本。
"""

import argparse
import filecmp
import json
import os
import random
import re
import subprocess
import sys
import time
from collections import Counter
from pathlib import Path
from urllib.parse import urlparse

from .capture import PageExtractionError, collect_one
from .dataset_integrity import ensure_dataset_marker, environment_matches, validate_sample
from .dataset_lock import LockUnavailableError, acquire_collection_locks, release_locks, validate_dataset_paths
from .yolo_labels import convert, render_review

# URL 校验使用精确 hostname；多个域名可以归入同一个站点配额。
SITE_NAMES = {
    "x.com": "x",
    "twitter.com": "x",
    "weibo.com": "weibo",
    "www.weibo.com": "weibo",
    "zhihu.com": "zhihu",
    "www.zhihu.com": "zhihu",
    "reddit.com": "reddit",
    "www.reddit.com": "reddit",
    "producthunt.com": "producthunt",
    "www.producthunt.com": "producthunt",
}
SITE_PREFIX_PATTERN = "|".join(re.escape(site) for site in sorted(set(SITE_NAMES.values())))
WINDOW_RESIZE_ATTEMPTS = 3


# 该异常表示实际窗口、缩放或主题不属于当前批次，调用方应停止整批采集。
class EnvironmentMismatchError(ValueError):
    """
    The active browser environment does not match the requested batch.
    """

    def __init__(self, message: str, fields: set[str]):
        super().__init__(message)
        self.fields = frozenset(fields)


# 读取所有在线显示器的全局边界，供窗口放置和完整包含检查使用。
CG_DISPLAYS_SWIFT = r"""
import CoreGraphics
import Foundation

var count: UInt32 = 0
CGGetOnlineDisplayList(0, nil, &count)
var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
CGGetOnlineDisplayList(count, &ids, &count)
let main = CGMainDisplayID()
let rows = ids.prefix(Int(count)).map { id -> [String: Any] in
    let bounds = CGDisplayBounds(id)
    return [
        "id": Int(id),
        "main": id == main,
        "x": bounds.origin.x,
        "y": bounds.origin.y,
        "width": bounds.width,
        "height": bounds.height,
    ]
}
let data = try! JSONSerialization.data(withJSONObject: rows)
print(String(data: data, encoding: .utf8)!)
"""


def applescript(script: str, *arguments: str) -> str:
    """
    从标准输入执行 AppleScript，并将附加参数作为 argv 原样传入。
    """
    result = subprocess.run(["osascript", "-", *arguments], input=script, capture_output=True, text=True, check=True)
    return result.stdout.strip()


def front_window_id() -> int:
    """
    返回 Chrome 当前前台窗口的 AppleScript ID。
    """
    return int(applescript('tell application "Google Chrome" to return id of front window'))


def display_bounds(name: str) -> tuple[int, int, int, int]:
    """
    返回主屏或唯一副屏的全局逻辑边界；多块副屏无法由 secondary 唯一指定。
    """
    result = subprocess.run(["swift", "-e", CG_DISPLAYS_SWIFT], capture_output=True, text=True, check=True)
    displays = json.loads(result.stdout)
    matches = [display for display in displays if bool(display["main"]) == (name == "main")]
    if not matches:
        raise RuntimeError("没有检测到主屏" if name == "main" else "没有检测到副屏")
    if len(matches) > 1:
        raise RuntimeError("检测到多个副屏，--display secondary 无法唯一选择")
    display = matches[0]
    return tuple(round(float(display[key])) for key in ("x", "y", "width", "height"))


def set_window_size(browser_window_id: int, width: int, height: int, target_display: tuple[int, int, int, int] | None = None) -> tuple[int, int, int, int]:
    """
    调整指定 Chrome 窗口，并复读实际边界以确认尺寸和目标屏归属。
    """
    arguments = [str(browser_window_id), str(width), str(height)]
    if target_display is not None:
        display_x, display_y, display_width, display_height = target_display
        if width > display_width or height > display_height:
            raise RuntimeError(f"目标显示器为 {display_width}×{display_height}，" f"无法容纳 {width}×{height} 的 Chrome 窗口")
        arguments.extend((str(display_x), str(display_y)))
    # Chrome 会保留最大化状态并在跨屏后重新铺满工作区；先解除最大化，再有限重试异步边界更新。
    for _ in range(WINDOW_RESIZE_ATTEMPTS):
        result = applescript(
            """
on run argv
  set expectedWindowId to item 1 of argv
  set requestedWidth to item 2 of argv as integer
  set requestedHeight to item 3 of argv as integer
  tell application "Google Chrome"
    repeat with targetWindow in windows
      if (id of targetWindow as text) is expectedWindowId then
        set index of targetWindow to 1
        set zoomed of targetWindow to false
        delay 0.2
        set currentBounds to bounds of targetWindow
        if (count of argv) is greater than 3 then
          set leftEdge to item 4 of argv as integer
          set topEdge to item 5 of argv as integer
        else
          set leftEdge to item 1 of currentBounds
          set topEdge to item 2 of currentBounds
        end if
        set bounds of targetWindow to {leftEdge, topEdge, ¬
          leftEdge + requestedWidth, topEdge + requestedHeight}
        delay 0.2
        set appliedBounds to bounds of targetWindow
        return (item 1 of appliedBounds as text) & "|" & ¬
          (item 2 of appliedBounds as text) & "|" & ¬
          (item 3 of appliedBounds as text) & "|" & ¬
          (item 4 of appliedBounds as text)
      end if
    end repeat
    error "Chrome window not found: " & expectedWindowId
  end tell
end run
""",
            *arguments,
        )
        try:
            # AppleScript 用分隔字符串返回四条边，先还原为左上角和右下角坐标。
            left, top, right, bottom = (int(value) for value in result.split("|"))
        except ValueError as error:
            raise RuntimeError(f"无法解析 Chrome 窗口边界: {result}") from error
        actual_width = right - left
        actual_height = bottom - top
        size_matches = (actual_width, actual_height) == (width, height)
        display_matches = target_display is None or (display_x <= left and display_y <= top and right <= display_x + display_width and bottom <= display_y + display_height)
        if size_matches and display_matches:
            return left, top, actual_width, actual_height
    actual_bounds = f"{left},{top},{right},{bottom}"
    if not size_matches:
        raise RuntimeError(f"Chrome 窗口 {browser_window_id} 取消最大化并重试 {WINDOW_RESIZE_ATTEMPTS} 次后仍无法设置为 {width}×{height}，" f"实际边界为 {actual_bounds}（{actual_width}×{actual_height}）；请确认窗口未处于全屏或其他桌面")
    raise RuntimeError(f"Chrome 窗口 {browser_window_id} 取消最大化并重试 {WINDOW_RESIZE_ATTEMPTS} 次后未完整落入指定显示器，" f"实际边界为 {actual_bounds}，目标显示器为 {target_display}")


def navigate(browser_window_id: int, url: str) -> None:
    """
    只导航指定 Chrome 窗口的活动标签页，并把该窗口置于最前。
    """
    applescript(
        """
on run argv
  set expectedWindowId to item 1 of argv
  set targetUrl to item 2 of argv
  tell application "Google Chrome"
    repeat with targetWindow in windows
      if (id of targetWindow as text) is expectedWindowId then
        set URL of active tab of targetWindow to targetUrl
        set index of targetWindow to 1
        return
      end if
    end repeat
    error "Chrome window not found: " & expectedWindowId
  end tell
end run
""",
        str(browser_window_id),
        url,
    )


def active_url(browser_window_id: int) -> str:
    """
    读取指定 Chrome 窗口活动标签页的当前 URL。
    """
    return applescript(
        """
on run argv
  set expectedWindowId to item 1 of argv
  tell application "Google Chrome"
    repeat with targetWindow in windows
      if (id of targetWindow as text) is expectedWindowId then
        return URL of active tab of targetWindow
      end if
    end repeat
    error "Chrome window not found: " & expectedWindowId
  end tell
end run
""",
        str(browser_window_id),
    )


def scroll(browser_window_id: int, amount: int) -> None:
    """
    在指定窗口的活动标签页内按 CSS px 垂直滚动。
    """
    applescript(
        """
on run argv
  set expectedWindowId to item 1 of argv
  set amount to item 2 of argv
  tell application "Google Chrome"
    repeat with targetWindow in windows
      if (id of targetWindow as text) is expectedWindowId then
        execute active tab of targetWindow javascript ¬
          ("window.scrollBy(0," & amount & "); 'ok'")
        return
      end if
    end repeat
    error "Chrome window not found: " & expectedWindowId
  end tell
end run
""",
        str(browser_window_id),
        str(amount),
    )


def read_urls(path: Path) -> list[str]:
    """
    读取去重的 HTTPS 采集清单，忽略空行和以 # 开头的说明行。
    """
    urls = []
    for line_number, raw in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        value = raw.strip()
        if not value or value.startswith("#"):
            continue
        parsed = urlparse(value)
        if parsed.scheme != "https" or parsed.hostname not in SITE_NAMES:
            raise ValueError(f"{path}:{line_number}: 不支持的 URL: {value}")
        urls.append(value)
    if not urls:
        raise ValueError(f"{path}: 没有可采集 URL")
    if len(urls) != len(set(urls)):
        raise ValueError(f"{path}: 存在重复 URL")
    return urls


def min_cards_for_url(url: str, configured_min: int) -> int:
    """
    已识别的内容详情页允许单卡；调用方必须传截图元数据中的最终 URL。
    """
    parsed = urlparse(url)
    site = SITE_NAMES.get(parsed.hostname)
    is_x_detail = site == "x" and re.fullmatch(r"/[A-Za-z0-9_]+/status/\d+(?:/(?:photo|video)/\d+)?", parsed.path.rstrip("/"))
    is_weibo_detail = site == "weibo" and re.fullmatch(r"/\d+/[A-Za-z0-9]+", parsed.path.rstrip("/"))
    is_zhihu_detail = site == "zhihu" and re.fullmatch(r"/question/\d+(?:/answer/\d+)?", parsed.path.rstrip("/"))
    is_reddit_detail = site == "reddit" and re.fullmatch(r"/r/[^/]+/comments/[A-Za-z0-9]+(?:/[^/]+)?", parsed.path.rstrip("/"))
    return 1 if is_x_detail or is_weibo_detail or is_zhihu_detail or is_reddit_detail else configured_min


def order_urls(urls: list[str], seed: int, batch: str) -> list[str]:
    """
    按「种子 + 批次」稳定打乱副本，使不同批次轮换 URL 顺序而不改入参。
    """
    ordered = urls.copy()
    random.Random(f"{seed}:{batch}").shuffle(ordered)
    return ordered


def is_top_sample(succeeded_for_site: int) -> bool:
    """
    按站点成功数安排顶部样本；失败尝试不推进每 10 张一次的节奏。
    """
    return succeeded_for_site % 10 == 0


def next_index(root: Path, batch: str) -> int:
    """
    从数据集所有子目录取批次最大序号，拒收样本的编号也不会被复用。
    """
    pattern = re.compile(rf"^(?:{SITE_PREFIX_PATTERN})_{re.escape(batch)}_(\d+)(?:\..+)?$")
    found = [int(match.group(1)) for path in root.rglob(f"*_{batch}_*") if path.is_file() if (match := pattern.fullmatch(path.name))]
    return max(found, default=0) + 1


def existing_hashes(shots_dir: Path) -> set[str]:
    """
    读取 shots 元数据中已登记的截图哈希，供新样本跨批次去重。
    """
    hashes = set()
    for path in shots_dir.glob("*.json"):
        try:
            value = json.loads(path.read_text(encoding="utf-8"))["capture"]["shotSha256"]
        except (KeyError, TypeError, json.JSONDecodeError):
            # 哈希扫描不承担完整性审计；损坏元数据由配额扫描或审计器判为无效。
            continue
        hashes.add(str(value))
    return hashes


def existing_batch_successes(shots_dir: Path, labels_dir: Path, review_dir: Path, batch: str, *, expect_width: int | None = None, expect_height: int | None = None, expect_zoom: int | None = None, expect_theme: str | None = None) -> Counter:
    """
    统计批次内满足四件套完整性、环境约束且截图哈希唯一的站点样本。
    """
    pattern = re.compile(rf"^({SITE_PREFIX_PATTERN})_{re.escape(batch)}_(\d+)\.json$")
    successes: Counter[str] = Counter()
    hashes: set[str] = set()
    for meta_path in shots_dir.glob(f"*_{batch}_*.json"):
        match = pattern.fullmatch(meta_path.name)
        if match is None:
            continue
        stem = meta_path.stem
        paths = (meta_path.with_suffix(".png"), meta_path, labels_dir / f"{stem}.txt", review_dir / f"{stem}.png")
        if not all(path.is_file() for path in paths):
            # 断点续采只继承完整样本；残缺文件不贡献配额，后续由审计器隔离。
            continue
        try:
            shot_hash, _ = validate_sample(paths)
            meta = json.loads(meta_path.read_text(encoding="utf-8"))
            matches = environment_matches(meta, width=expect_width, height=expect_height, zoom=expect_zoom, theme=expect_theme)
        except (json.JSONDecodeError, KeyError, OSError, TypeError, ValueError):
            continue
        if matches and shot_hash not in hashes:
            # 一个截图哈希在整个批次中只计一次，即使文件被复制到另一个站点前缀。
            hashes.add(shot_hash)
            successes[match.group(1)] += 1
    return successes


def site_target_status(sites: set[str], successes: Counter, target: int | None) -> list[dict]:
    """
    生成稳定排序的站点配额状态；未启用配额时不输出状态行。
    """
    if target is None:
        return []
    return [{"site": site, "target": target, "succeeded": successes[site], "missing": max(0, target - successes[site])} for site in sorted(sites)]


def reject(root: Path, stem: str, *paths: Path, cleanup: dict | None = None) -> None:
    """
    把样本文件保留原相对路径移入 rejected，并支持中断后幂等续搬。
    """
    relatives = []
    for path in paths:
        try:
            relatives.append((path, path.relative_to(root)))
        except ValueError as error:
            # relative_to 是首道写入边界，避免隔离操作把数据集外文件搬入受管目录。
            raise ValueError(f"拒绝移动数据集目录外的文件: {path}") from error

    rejected = root / "rejected"
    destination = rejected / stem
    staging = rejected / f".{stem}.moving"
    # 临时目录表示搬运尚未提交，最终目录表示上次调用已完成或正在补齐同一隔离项。
    if destination.is_symlink() or (destination.exists() and not destination.is_dir()):
        raise ValueError(f"隔离目标必须是普通目录: {destination}")
    if staging.is_symlink() or (staging.exists() and not staging.is_dir()):
        raise ValueError(f"隔离临时目标必须是普通目录: {staging}")
    if destination.exists() and staging.exists():
        raise FileExistsError(f"隔离目标和临时目录同时存在: {stem}")

    working = destination if destination.exists() else staging
    if any(path.exists() for path, _ in relatives) or working.exists():
        working.mkdir(parents=True, exist_ok=True)
        manifest = working / "cleanup.json"
        # 审计器写入的原因只在首次隔离时创建，重试不会改写既有处置记录。
        if cleanup is not None and (manifest.is_symlink() or (manifest.exists() and not manifest.is_file())):
            raise ValueError(f"清理说明必须是普通文件: {manifest}")
        if cleanup is not None and not manifest.exists():
            temporary = working / f".cleanup.json.{os.getpid()}.tmp"
            try:
                temporary.write_text(json.dumps(cleanup, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
                temporary.replace(manifest)
            except BaseException:
                temporary.unlink(missing_ok=True)
                raise
        for path, relative in relatives:
            if path.is_symlink():
                raise ValueError(f"拒绝移动符号链接: {path}")
            if not path.exists():
                continue
            target_parent = working
            for part in relative.parts[:-1]:
                target_parent /= part
                if target_parent.is_symlink() or (target_parent.exists() and not target_parent.is_dir()):
                    raise ValueError(f"隔离路径必须是普通目录: {target_parent}")
                target_parent.mkdir(exist_ok=True)
            target = target_parent / relative.name
            if target.is_symlink():
                raise ValueError(f"隔离目标不能是符号链接: {target}")
            if target.exists():
                # 中断重试可能同时留下源文件和已搬副本；仅内容完全一致时删除源文件。
                if not target.is_file() or not filecmp.cmp(path, target, shallow=False):
                    raise FileExistsError(f"拒绝覆盖已有隔离文件: {target}")
                path.unlink()
            else:
                path.replace(target)
        if working == staging:
            # 所有文件搬完后再切换目录名，审计器据此区分完整隔离和中断状态。
            staging.rename(destination)
    print(json.dumps({"status": "rejected", "stem": stem}, ensure_ascii=False), file=sys.stderr)


def check_expected(meta: dict, args: argparse.Namespace) -> None:
    """
    校验元数据中的实际外框、缩放和主题是否属于命令声明的采集环境。
    """
    capture = meta["capture"]
    actual = {"width": round(float(meta["outerWidth"])), "height": round(float(meta["outerHeight"])), "zoom": int(capture["browserZoomPercent"]), "theme": meta["theme"]}
    expected = {"width": args.expect_width, "height": args.expect_height, "zoom": args.expect_zoom, "theme": args.expect_theme}
    mismatches = {key: f"{key}={actual[key]} (预期 {value})" for key, value in expected.items() if value is not None and actual[key] != value}
    if mismatches:
        raise EnvironmentMismatchError("采集环境不匹配: " + ", ".join(mismatches.values()), set(mismatches))


def save_meta(path: Path, meta: dict) -> None:
    """
    在同目录写临时文件后原子替换元数据，避免暴露半写入的 JSON。
    """
    temporary = path.parent / f".{path.name}.{os.getpid()}.tmp"
    try:
        temporary.write_text(json.dumps(meta, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        temporary.replace(path)
    except Exception:
        temporary.unlink(missing_ok=True)
        raise


def _run_collection(args: argparse.Namespace, urls: list[str], required_sites: set[str], browser_window_id: int) -> int:
    """
    执行一个批次，样本通过采集、环境、去重和标签校验后再生成审核图。
    """
    if args.window_width is not None:
        target_display = display_bounds(args.display) if args.display is not None else None
        left, top, width, height = set_window_size(browser_window_id, args.window_width, args.window_height, target_display)
        print(json.dumps({"status": "window", "browserWindowId": browser_window_id, "display": args.display, "x": left, "y": top, "width": width, "height": height}, ensure_ascii=False))
    shots_dir = args.out / "raw" / "shots"
    labels_dir = args.out / "raw" / "labels"
    review_dir = args.out / "review"
    shots_dir.mkdir(parents=True, exist_ok=True)
    # 序号扫描整个数据集，确保正常、残缺和已隔离的历史编号都不会被覆盖。
    index = next_index(args.out, args.batch)
    rng = random.Random(f"{args.seed}:{args.batch}")
    distribution: Counter[tuple] = Counter()
    sources: Counter[tuple[str, str]] = Counter()
    # 配额模式从磁盘有效样本续算；无配额模式只用本次成功数控制顶部样本比例。
    site_successes = existing_batch_successes(shots_dir, labels_dir, review_dir, args.batch, expect_width=args.expect_width, expect_height=args.expect_height, expect_zoom=args.expect_zoom, expect_theme=args.expect_theme) if args.target_per_site is not None else Counter()
    # 哈希覆盖 shots 中所有批次，位置键只防止本次进程在同一页面位置重复取样。
    hashes = existing_hashes(shots_dir)
    positions = set()
    top_attempted_at: dict[str, int] = {}
    succeeded = rejected = failed = redirects = truncated_images = 0
    consecutive_theme_mismatches = 0

    for requested_url in urls:
        requested_site = SITE_NAMES[urlparse(requested_url).hostname]
        # 一个站点达标后仍继续处理另一个站点，不再为已完成站点创建新编号。
        if args.target_per_site is not None and site_successes[requested_site] >= args.target_per_site:
            continue
        navigate(browser_window_id, requested_url)
        time.sleep(args.page_wait)
        final_url = active_url(browser_window_id)
        hostname = urlparse(final_url).hostname
        if hostname not in SITE_NAMES:
            print(json.dumps({"status": "failed", "url": requested_url, "error": f"被重定向到不支持的页面: {final_url}"}, ensure_ascii=False), file=sys.stderr)
            failed += args.samples_per_url
            continue
        site = SITE_NAMES[hostname]
        # x.com 与 twitter.com 归为同一站点；只有跨到另一类站点才视为错误。
        if site != requested_site:
            print(json.dumps({"status": "failed", "url": requested_url, "error": f"站点发生跨域重定向: {final_url}"}, ensure_ascii=False), file=sys.stderr)
            failed += args.samples_per_url
            continue

        scroll(browser_window_id, -10_000_000)
        for sample_number in range(args.samples_per_url):
            if args.target_per_site is not None and site_successes[site] >= args.target_per_site:
                break
            success_count = site_successes[site]
            # 已成功 0、10、20…张时只尝试一次页面顶部；顶部被拒后继续下滚，避免重复生成同一坏样本。
            if is_top_sample(success_count) and top_attempted_at.get(site) != success_count:
                top_attempted_at[site] = success_count
                if sample_number:
                    scroll(browser_window_id, -10_000_000)
            else:
                scroll(browser_window_id, rng.randint(args.scroll_min, args.scroll_max))
            stem = f"{SITE_NAMES[hostname]}_{args.batch}_{index:05d}"
            shot = shots_dir / f"{stem}.png"
            meta_path = shots_dir / f"{stem}.json"
            label = labels_dir / f"{stem}.txt"
            review = review_dir / f"{stem}.png"
            index += 1
            try:
                # 仅重试页面或截图暂态错误；参数、格式和数据校验错误直接进入拒收流程。
                last_error: Exception = RuntimeError("DOM 在截图前后持续变化")
                for attempt in range(args.retries):
                    try:
                        if collect_one(browser_window_id, stem, shots_dir, args.settle_seconds, hostname, args.browser_ui_height):
                            break
                    except (RuntimeError, subprocess.CalledProcessError) as error:
                        last_error = error
                    if attempt + 1 < args.retries:
                        time.sleep(args.settle_seconds)
                else:
                    raise last_error

                meta = json.loads(meta_path.read_text(encoding="utf-8"))
                requested = urlparse(requested_url)
                actual = urlparse(meta["url"])
                # 跳转判定比较 hostname 和去除尾部斜杠的 path，不把查询参数变化计为跳转。
                redirected = (requested.hostname, requested.path.rstrip("/") or "/") != (actual.hostname, actual.path.rstrip("/") or "/")
                # source 同时保留清单入口和截图时页面，便于追溯站内跳转后的真实来源。
                meta["source"] = {"requestedUrl": requested_url, "finalUrl": meta["url"], "redirected": redirected}
                save_meta(meta_path, meta)
                if redirected:
                    redirects += 1
                    print(json.dumps({"status": "redirected", "requestedUrl": requested_url, "finalUrl": meta["url"]}, ensure_ascii=False), file=sys.stderr)
                # 环境检查在标签生成前执行，避免错误环境样本进入训练目录。
                check_expected(meta, args)
                consecutive_theme_mismatches = 0
                shot_hash = str(meta["capture"]["shotSha256"])
                position = (meta["url"], round(float(meta["scrollY"]), 3), round(float(meta["outerWidth"])), round(float(meta["outerHeight"])), meta["capture"]["browserZoomPercent"], meta["theme"])
                if shot_hash in hashes:
                    raise ValueError("截图与已有有效样本完全重复")
                if position in positions:
                    raise ValueError("本次运行中同一 URL 的滚动位置重复")
                # convert 原子写标签；审核图成功生成后，样本才计入配额和运行统计。
                summary = convert(shot, meta_path, label, min_cards=min_cards_for_url(meta["url"], args.min_cards), max_cards=args.max_cards)
                render_review(shot, summary.pop("lines"), review)
                hashes.add(shot_hash)
                positions.add(position)
                sources[(requested_url, meta["url"])] += 1
                truncated_images += int(summary["truncated"] > 0)
                key = (hostname, round(float(meta["outerWidth"])), round(float(meta["outerHeight"])), meta["capture"]["browserZoomPercent"], meta["theme"])
                distribution[key] += 1
                site_successes[site] += 1
                succeeded += 1
                print(json.dumps({"status": "ok", "stem": stem, **summary}, ensure_ascii=False))
            except KeyboardInterrupt:
                # 中断前先隔离本次编号可能产生的部分四件套，再由 main 的 finally 释放锁。
                reject(args.out, stem, shot, meta_path, label, review)
                raise
            except FileExistsError as error:
                # 文件已存在时不搬移，避免把不属于本次尝试的同名历史样本误隔离。
                print(json.dumps({"status": "failed", "stem": stem, "url": final_url, "error": str(error)}, ensure_ascii=False), file=sys.stderr)
                failed += 1
            except PageExtractionError as error:
                reject(args.out, stem, shot, meta_path, label, review)
                if error.code not in {"NO_VISIBLE_CARDS", "THEME_BACKGROUND_NOT_FOUND"}:
                    # 未知错误码表示提取器自身或配置异常，继续遍历 URL 只会重复制造拒收样本。
                    print(json.dumps({"status": "extractor_error", "stem": stem, "url": final_url, "error": error.details}, ensure_ascii=False), file=sys.stderr)
                    return 1
                # 页面语义错误完成本 URL 的暂态重试后，不再为同一页面重复消耗剩余样本次数。
                print(json.dumps({"status": "page_extraction_error", "stem": stem, "url": final_url, "error": str(error), "skipRemainingSamples": True}, ensure_ascii=False), file=sys.stderr)
                rejected += 1
                break
            except EnvironmentMismatchError as error:
                reject(args.out, stem, shot, meta_path, label, review)
                rejected += 1
                if error.fields == {"theme"}:
                    consecutive_theme_mismatches += 1
                    if consecutive_theme_mismatches < 2:
                        print(json.dumps({"status": "theme_mismatch_pending", "stem": stem, "url": final_url, "error": str(error)}, ensure_ascii=False), file=sys.stderr)
                        continue
                # 尺寸和缩放不符是稳定环境错误；主题连续两次不符也确认当前批次环境错误。
                print(json.dumps({"status": "environment_mismatch", "stem": stem, "url": final_url, "error": str(error)}, ensure_ascii=False), file=sys.stderr)
                return 1
            except Exception as error:
                # 单张内容或转换失败只隔离当前编号，后续 URL 仍可继续补足配额。
                reject(args.out, stem, shot, meta_path, label, review)
                print(json.dumps({"status": "error", "stem": stem, "url": final_url, "error": str(error)}, ensure_ascii=False), file=sys.stderr)
                rejected += 1

    targets = site_target_status(required_sites, site_successes, args.target_per_site)
    target_unmet = any(item["missing"] for item in targets)
    # succeeded 等运行计数只描述本次进程；siteTargets 包含断点续采继承的历史有效样本。
    print(json.dumps({"succeeded": succeeded, "rejected": rejected, "failed": failed, "redirects": redirects, "truncatedImageRatio": round(truncated_images / succeeded, 4) if succeeded else 0, "siteTargets": targets, "distribution": [{"host": key[0], "width": key[1], "height": key[2], "zoom": key[3], "theme": key[4], "count": count} for key, count in sorted(distribution.items())], "sources": [{"requestedUrl": key[0], "finalUrl": key[1], "count": count} for key, count in sorted(sources.items())]}, ensure_ascii=False, indent=2))
    # 只要本轮出现失败、已隔离拒收或配额缺口，就让上层矩阵调度重新检查磁盘上的最终有效配额。
    return 1 if rejected or failed or target_unmet else 0


def main() -> int:
    """
    解析并校验 CLI 参数，在数据集锁和 Chrome 窗口锁内执行采集批次。
    """
    parser = argparse.ArgumentParser(description="从 urls.txt 自动导航、滚动、采集、转 YOLO 并生成审核图")
    parser.add_argument("--urls", type=Path, default=Path("urls.txt"), help="URL 清单，默认 urls.txt")
    parser.add_argument("--out", type=Path, default=Path("feed_dataset"), help="数据集输出根目录，默认 feed_dataset")
    parser.add_argument("--batch", default="batch", help="批次名，用于生成样本文件名前缀")
    parser.add_argument("--browser-window-id", type=int, help="Chrome AppleScript 窗口 ID；默认使用前台窗口")
    parser.add_argument("--display", choices=("main", "secondary"), help="把目标 Chrome 窗口移到主屏或唯一副屏")
    parser.add_argument("--window-width", type=int, help="采集前设置的 Chrome 外框逻辑宽度，需和 --window-height 同时提供")
    parser.add_argument("--window-height", type=int, help="采集前设置的 Chrome 外框逻辑高度，需和 --window-width 同时提供")
    parser.add_argument("--samples-per-url", type=int, default=3, help="每个 URL 的最大截图数量，默认 3")
    parser.add_argument("--target-per-site", type=int, help="同一批次中 URL 清单内每个站点需要累计成功的图片数")
    parser.add_argument("--limit", type=int, help="只处理 URL 清单中的前 N 条，用于小批验证")
    parser.add_argument("--page-wait", type=float, default=5, help="导航后等待页面加载的秒数，默认 5")
    parser.add_argument("--settle-seconds", type=float, default=0.8, help="滚动后等待布局稳定的秒数，默认 0.8")
    parser.add_argument("--retries", type=int, default=3, help="单张截图的最大重试次数，默认 3")
    parser.add_argument("--scroll-min", type=int, default=500, help="相邻截图之间的最小随机滚动量，单位为 CSS px")
    parser.add_argument("--scroll-max", type=int, default=1200, help="相邻截图之间的最大随机滚动量，单位为 CSS px")
    parser.add_argument("--browser-ui-height", type=float, default=87, help="Chrome 顶部 UI 的逻辑高度，默认 87 pt")
    parser.add_argument("--min-cards", type=int, default=1, help="列表页单张有效截图允许的最少卡片数；已识别的详情页始终允许 1，默认 1")
    parser.add_argument("--max-cards", type=int, default=15, help="单张有效截图允许的最多卡片数，默认 15")
    parser.add_argument("--expect-width", type=int, help="只校验、不设置 Chrome 外框逻辑宽度")
    parser.add_argument("--expect-height", type=int, help="只校验、不设置 Chrome 外框逻辑高度")
    parser.add_argument("--expect-zoom", type=int, choices=(90, 100, 110), help="校验浏览器缩放比例")
    parser.add_argument("--expect-theme", choices=("light", "dark"), help="校验页面实际主题")
    parser.add_argument("--seed", type=int, default=1, help="URL 排序和随机滚动种子，默认 1")
    args = parser.parse_args()

    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_-]*", args.batch):
        parser.error("--batch 只能包含字母、数字、下划线和连字符")
    if args.browser_window_id is not None and args.browser_window_id <= 0:
        parser.error("--browser-window-id 必须大于 0")
    if args.samples_per_url < 1 or args.retries < 1:
        parser.error("--samples-per-url 和 --retries 必须大于 0")
    if args.target_per_site is not None and args.target_per_site < 1:
        parser.error("--target-per-site 必须大于 0")
    if args.limit is not None and args.limit < 1:
        parser.error("--limit 必须大于 0")
    if args.page_wait < 0 or args.settle_seconds < 0:
        parser.error("等待时间不能为负")
    if not 0 <= args.scroll_min <= args.scroll_max:
        parser.error("滚动范围无效")
    if args.browser_ui_height <= 0:
        parser.error("--browser-ui-height 必须大于 0")
    if not 1 <= args.min_cards <= args.max_cards:
        parser.error("卡片数范围无效")
    if (args.window_width is None) != (args.window_height is None):
        parser.error("--window-width 和 --window-height 必须同时提供")
    if args.display is not None and args.window_width is None:
        parser.error("--display 需要同时提供 --window-width 和 --window-height")
    for name in ("window_width", "window_height", "expect_width", "expect_height"):
        value = getattr(args, name)
        if value is not None and value <= 0:
            parser.error(f"--{name.replace('_', '-')} 必须大于 0")
    if args.window_width is not None:
        if args.expect_width not in (None, args.window_width):
            parser.error("--expect-width 必须与 --window-width 一致")
        if args.expect_height not in (None, args.window_height):
            parser.error("--expect-height 必须与 --window-height 一致")
        args.expect_width = args.window_width
        args.expect_height = args.window_height

    # limit 先裁剪清单，按站点配额只作用于裁剪后仍在本次输入中的站点。
    urls = read_urls(args.urls)
    if args.limit is not None:
        urls = urls[: args.limit]
    required_sites = {SITE_NAMES[urlparse(url).hostname] for url in urls}
    urls = order_urls(urls, args.seed, args.batch)
    browser_window_id = args.browser_window_id if args.browser_window_id is not None else front_window_id()
    try:
        # 同时锁住数据集和 Chrome 窗口，防止其他采集或审计进程改文件或移动同一窗口。
        validate_dataset_paths(args.out)
        lock_handles = acquire_collection_locks(args.out, browser_window_id)
    except (LockUnavailableError, OSError, ValueError) as error:
        print(json.dumps({"status": "locked", "error": str(error)}, ensure_ascii=False), file=sys.stderr)
        return 2
    try:
        # 标识文件在持锁后创建或校验，避免两个进程并发初始化同一数据集身份。
        ensure_dataset_marker(args.out)
        return _run_collection(args, urls, required_sites, browser_window_id)
    finally:
        release_locks(lock_handles)


if __name__ == "__main__":
    raise SystemExit(main())
