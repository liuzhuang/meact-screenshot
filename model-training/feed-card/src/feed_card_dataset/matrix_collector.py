#!/usr/bin/env python3
"""
Run the fixed collection matrix through the existing collector.
"""

import argparse
import json
import math
import os
import shlex
import subprocess
import sys
from collections import Counter
from contextlib import redirect_stderr, redirect_stdout
from dataclasses import dataclass, replace
from datetime import datetime
from itertools import groupby
from pathlib import Path
from urllib.parse import urlparse

from .collector import SITE_NAMES, existing_batch_successes, front_window_id, read_urls
from .dataset_lock import (LockUnavailableError, acquire_dataset_lock, release_locks, validate_dataset_paths)


# 一个组合描述一次采集器子进程可以固定和校验的完整环境；缩放与主题仍需人工在页面中切换。
@dataclass(frozen=True)
class CollectionCombination:
    width: int
    height: int
    display: str
    zoom: int
    theme: str
    samples_per_url: int
    target_per_site: int

    @property
    def batch(self) -> str:
        # 固定矩阵中窗口宽度唯一对应高度和屏幕，因此批次名只保留宽度、缩放和主题，作为断点续采时的文件名前缀。
        return f"chrome_w{self.width}_zoom{self.zoom}_{self.theme}"


# 主副屏档位不仅决定窗口尺寸，也决定采集器把 Chrome 移到哪块屏幕。
WINDOWS = ((1512, 855, "main"), (1728, 988, "main"), (1920, 1050, "secondary"), (2560, 1410, "secondary"))

# 每项依次为缩放、主题、单 URL 尝试数和单站点配额；六种环境在每个窗口档位上合计恰好 100 张/站点。
ENVIRONMENTS = ((100, "light", 4, 35), (100, "dark", 4, 35), (90, "light", 1, 8), (90, "dark", 1, 7), (110, "light", 1, 7), (110, "dark", 1, 8))

# 先按缩放和主题、再按四个窗口档位展开，保证执行时同一组人工环境确认只提示一次。
V1_MATRIX = tuple(CollectionCombination(width, height, display, zoom, theme, samples_per_url, target_per_site) for zoom, theme, samples_per_url, target_per_site in ENVIRONMENTS for width, height, display in WINDOWS)


class TeeTextIO:
    """
    把矩阵进程的文本同时写到原控制台和本次执行日志。
    """

    def __init__(self, *streams):
        self.streams = streams

    def write(self, text: str) -> int:
        for stream in self.streams:
            stream.write(text)
        return len(text)

    def flush(self) -> None:
        for stream in self.streams:
            stream.flush()


def stream_subprocess(command: list[str], *, check: bool = False) -> subprocess.CompletedProcess:
    """
    合并并逐行转发采集子进程输出，使控制台和执行日志同步获得完整内容。
    """
    with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, encoding="utf-8", errors="replace", bufsize=1) as process:
        if process.stdout is None:
            raise RuntimeError("无法读取采集子进程输出")
        for line in process.stdout:
            print(line, end="", flush=True)
        result = subprocess.CompletedProcess(command, process.wait())
    if check:
        result.check_returncode()
    return result


# “已完成”要求四件套内容、采集环境和站点配额都有效，不能只根据同名文件存在来跳过采集。
def combination_complete(root: Path, combination: CollectionCombination, sites: frozenset[str]) -> bool:
    if not root.exists():
        return False
    validate_dataset_paths(root)
    # 扫描期间持有数据集锁，避免采集器或审计器同时增删文件而得到跨时刻的配额快照。
    lock_handles = acquire_dataset_lock(root)
    try:
        counts = existing_batch_successes(root / "raw" / "shots", root / "raw" / "labels", root / "review", combination.batch, expect_width=combination.width, expect_height=combination.height, expect_zoom=combination.zoom, expect_theme=combination.theme)
        return bool(sites) and all(counts[site] >= combination.target_per_site for site in sites)
    finally:
        release_locks(lock_handles)


# 子进程显式复用当前解释器，确保矩阵入口与单组合采集器使用同一套已安装代码和依赖。
def collector_command(combination: CollectionCombination, urls: Path, out: Path, browser_window_id: int | None, browser_ui_height: float) -> list[str]:
    command = [sys.executable, "-u", "-m", "feed_card_dataset.collector", "--urls", str(urls), "--out", str(out), "--batch", combination.batch, "--display", combination.display, "--window-width", str(combination.width), "--window-height", str(combination.height), "--samples-per-url", str(combination.samples_per_url), "--target-per-site", str(combination.target_per_site), "--expect-zoom", str(combination.zoom), "--expect-theme", combination.theme, "--browser-ui-height", str(browser_ui_height)]
    if browser_window_id is not None:
        command.extend(("--browser-window-id", str(browser_window_id)))
    return command


# 矩阵调度只负责断点规划、人工环境分组和子进程故障边界；单张采集、校验与落盘仍全部复用 collector。
def run_matrix(urls: Path, out: Path, *, browser_window_id: int | None = None, browser_ui_height: float = 87, dry_run: bool = False, target_per_site: int | None = None, combinations: tuple[CollectionCombination, ...] = V1_MATRIX, runner=None, prompt=None) -> int:
    site_url_counts = Counter(SITE_NAMES[urlparse(url).hostname] for url in read_urls(urls))
    required_sites = frozenset(site_url_counts)
    if target_per_site is not None:
        combinations = tuple(replace(combination, target_per_site=target_per_site) for combination in combinations)
    adjusted_combinations = []
    for combination in combinations:
        required_attempts = max(math.ceil(combination.target_per_site / count) for count in site_url_counts.values())
        adjusted_combinations.append(replace(combination, samples_per_url=max(combination.samples_per_url, required_attempts)))
    combinations = tuple(adjusted_combinations)
    # 每次启动都从有效四件套重新计算缺口，因此中断后可以直接运行同一命令继续。
    pending = [combination for combination in combinations if not combination_complete(out, combination, required_sites)]
    skipped = len(combinations) - len(pending)
    if dry_run:
        # dry-run 仍读取 URL 清单来派生站点，但不读取前台窗口或创建日志。
        for combination in pending:
            print(shlex.join(collector_command(combination, urls, out, browser_window_id, browser_ui_height)))
        print(json.dumps({"status": "planned", "pending": len(pending), "skipped": skipped}, ensure_ascii=False))
        return 0
    if not pending:
        print(json.dumps({"status": "complete", "pending": 0, "skipped": skipped}, ensure_ascii=False))
        return 0

    runner = runner or stream_subprocess
    prompt = prompt or input
    completed = 0
    warnings = 0
    try:
        # V1_MATRIX 的排列让相同缩放和主题保持连续；已完成项被过滤后，剩余项仍可安全用 groupby 合并提示。
        for (zoom, theme), group in groupby(pending, key=lambda combination: (combination.zoom, combination.theme)):
            group_combinations = tuple(group)
            theme_name = "浅色" if theme == "light" else "深色"
            # 未显式指定窗口时，提示还要求先把目标窗口置前；缩放和主题仍由采集器逐张校验。
            window_prompt = "，并把目标 Chrome 窗口置于最前" if browser_window_id is None else ""
            site_names = "、".join(sorted(required_sites))
            prompt(f"请确认 {site_names} 均为 {zoom}% 缩放、{theme_name}主题{window_prompt}，" f"然后按 Enter 开始 {len(group_combinations)} 个窗口档位：")
            if browser_window_id is None:
                # 用户确认后再固定默认窗口，避免确认页面时切换 Chrome 导致驱动旧窗口。
                try:
                    browser_window_id = front_window_id()
                except (OSError, subprocess.CalledProcessError, ValueError) as error:
                    print(json.dumps({"status": "window_selection_error", "error": str(error)}, ensure_ascii=False), file=sys.stderr)
                    return 2
            for combination in group_combinations:
                command = collector_command(combination, urls, out, browser_window_id, browser_ui_height)
                print(json.dumps({"status": "starting", "batch": combination.batch, "display": combination.display}, ensure_ascii=False))
                result = runner(command, check=False)
                if result.returncode:
                    # collector 会因中途拒绝样本返回 1；若最终有效配额已经满足，这一组合可记为带警告完成并继续矩阵。
                    if result.returncode == 1 and combination_complete(out, combination, required_sites):
                        warnings += 1
                        completed += 1
                        print(json.dumps({"status": "completed_with_warnings", "batch": combination.batch, "returncode": result.returncode}, ensure_ascii=False), file=sys.stderr)
                        continue
                    print(json.dumps({"status": "stopped", "batch": combination.batch, "returncode": result.returncode}, ensure_ascii=False), file=sys.stderr)
                    return result.returncode if result.returncode > 0 else 128 - result.returncode
                if not combination_complete(out, combination, required_sites):
                    # 子进程返回 0 不是完成依据，最终仍以重新加锁扫描得到的有效样本配额为准。
                    print(json.dumps({"status": "stopped", "batch": combination.batch, "returncode": 1, "error": "采集器返回成功，但有效样本配额未完成"}, ensure_ascii=False), file=sys.stderr)
                    return 1
                completed += 1
    except KeyboardInterrupt:
        print("\n矩阵采集已中断，可使用同一命令继续补采。", file=sys.stderr)
        return 130
    except EOFError:
        print("无法读取环境确认，矩阵采集已停止。", file=sys.stderr)
        return 2

    print(json.dumps({"status": "complete", "completed": completed, "skipped": skipped, "warnings": warnings}, ensure_ascii=False))
    return 0


# CLI 只校验矩阵层参数；每个组合的站点、窗口和环境约束由生成的 collector 参数继续校验。
def main() -> int:
    parser = argparse.ArgumentParser(description="顺序执行 URL 清单内各站点的 24 组窗口、缩放和主题采集组合")
    parser.add_argument("--urls", type=Path, default=Path("urls.txt"))
    parser.add_argument("--out", type=Path, default=Path("feed_dataset"))
    parser.add_argument("--browser-window-id", type=int)
    parser.add_argument("--browser-ui-height", type=float, default=87)
    parser.add_argument("--target-per-site", type=int, help="覆盖每个组合的单站点配额，用于独立试采")
    parser.add_argument("--dry-run", action="store_true", help="只打印尚未完成的采集命令")
    args = parser.parse_args()
    if args.browser_window_id is not None and args.browser_window_id <= 0:
        parser.error("--browser-window-id 必须大于 0")
    if args.browser_ui_height <= 0:
        parser.error("--browser-ui-height 必须大于 0")
    if args.target_per_site is not None and args.target_per_site <= 0:
        parser.error("--target-per-site 必须大于 0")
    if not args.urls.is_file():
        parser.error(f"URL 清单不存在: {args.urls}")
    if args.dry_run:
        try:
            return run_matrix(args.urls, args.out, browser_window_id=args.browser_window_id, browser_ui_height=args.browser_ui_height, dry_run=True, target_per_site=args.target_per_site)
        except (LockUnavailableError, OSError, ValueError) as error:
            print(json.dumps({"status": "locked", "error": str(error)}, ensure_ascii=False), file=sys.stderr)
            return 2

    started_at = datetime.now().astimezone()
    log_dir = args.out.parent / "collection_logs"
    log_path = log_dir / f"feed-card-collect-matrix-{started_at:%Y%m%dT%H%M%S%f%z}-{os.getpid()}.log"
    try:
        log_dir.mkdir(parents=True, exist_ok=True)
        log_file = log_path.open("x", encoding="utf-8", buffering=1)
    except OSError as error:
        print(json.dumps({"status": "logging_error", "path": str(log_path), "error": str(error)}, ensure_ascii=False), file=sys.stderr)
        return 2

    with log_file, redirect_stdout(TeeTextIO(sys.stdout, log_file)), redirect_stderr(TeeTextIO(sys.stderr, log_file)):
        print(json.dumps({"status": "logging", "path": str(log_path.resolve()), "startedAt": started_at.isoformat()}, ensure_ascii=False))
        try:
            returncode = run_matrix(args.urls, args.out, browser_window_id=args.browser_window_id, browser_ui_height=args.browser_ui_height, target_per_site=args.target_per_site)
        except (LockUnavailableError, OSError, ValueError) as error:
            print(json.dumps({"status": "locked", "error": str(error)}, ensure_ascii=False), file=sys.stderr)
            returncode = 2
        print(json.dumps({"status": "logging_finished", "path": str(log_path.resolve()), "returncode": returncode, "finishedAt": datetime.now().astimezone().isoformat()}, ensure_ascii=False))
        return returncode


if __name__ == "__main__":
    raise SystemExit(main())
