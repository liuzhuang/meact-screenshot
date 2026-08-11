#!/usr/bin/env python3
"""
把已校验的 DOM 可见矩形转换为原始窗口截图坐标系中的单类别 YOLO 标签。
"""

import argparse
import hashlib
import json
import os
import statistics
from pathlib import Path

from PIL import Image, ImageDraw

from .dataset_lock import acquire_dataset_lock, managed_dataset_root, release_locks
from .geometry import validate_capture_geometry
from .letterbox import letterbox_scale

# 下游 letterbox 后高度不足该值的框视为噪声标签；阈值以画布像素计，不随截图分辨率变化。
MIN_CANVAS_H = 20


def convert(shot_path: Path, meta_path: Path, out_path: Path, *, min_cards: int = 1, max_cards: int = 15, max_width_spread: float = 0.02, force: bool = False) -> dict:
    """
    校验 PNG/JSON 配对并把卡片可见区域原子写成 YOLO 标签；
    输入卡片坐标以 viewport 左上角为原点、单位为 CSS px；
    输出每行固定为类别 0，
    以及按原始截图宽高归一化的中心点和尺寸；
    函数不会生成固定画布，
    只用同一 letterbox 比例过滤缩小后过矮的框。
    """
    if not 1 <= min_cards <= max_cards:
        raise ValueError("卡片数范围无效")
    if shot_path.stem != meta_path.stem or shot_path.stem != out_path.stem:
        raise ValueError("截图、元数据和标签必须使用相同 stem")
    if out_path.exists() and not force:
        raise FileExistsError(f"拒绝覆盖已有标签: {out_path}")

    meta = json.loads(meta_path.read_text(encoding="utf-8"))
    with Image.open(shot_path) as image:
        shot_w, shot_h = image.size
    capture = meta["capture"]
    if [shot_w, shot_h] != capture["shotSize"]:
        raise ValueError(f"{shot_path.name}: 截图尺寸与元数据签名不一致")
    if hashlib.sha256(shot_path.read_bytes()).hexdigest() != capture["shotSha256"]:
        raise ValueError(f"{shot_path.name}: 截图内容与元数据签名不一致")

    dpr = float(meta["dpr"])
    chrome_h, side = validate_capture_geometry(shot_w, shot_h, meta, shot_path.name)

    # 使用完整 css 宽度而非被 viewport 裁短的可见宽度，避免把正常截断误判为选择器层级混杂。
    css_widths = [float(card["css"][2]) - float(card["css"][0]) for card in meta["cards"]]
    median_width = statistics.median(css_widths)
    width_spread = (max(css_widths) - min(css_widths)) / median_width if median_width else 1.0
    if width_spread > max_width_spread:
        raise ValueError(f"{shot_path.name}: 卡片宽度离散 {width_spread:.1%}，疑似选择器层级不一致")

    # 下游按宽高等比缩放并补边到固定画布；这里只借用相同比例，不实际缩放截图或标签。
    scale = letterbox_scale(shot_w, shot_h)
    boxes = []
    for card in meta["cards"]:
        # 新元数据优先使用已扣除 viewport 边缘及顶部/底部遮挡栏的可见框，css 是旧数据兼容回退。
        x1, y1, x2, y2 = (float(value) for value in card.get("visibleCss", card["css"]))
        # x 轴经几何校验后与截图左边缘重合；y 轴还需越过不属于网页 viewport 的 Chrome 顶部 UI。
        x1, x2 = x1 * dpr, x2 * dpr
        y1, y2 = y1 * dpr + chrome_h, y2 * dpr + chrome_h
        # 二次裁剪防止浮点和浏览器边界取整把框带出原图；网页内容不得回到顶部 UI 区域。
        x1, x2 = max(0.0, x1), min(float(shot_w), x2)
        y1, y2 = max(chrome_h, y1), min(float(shot_h), y2)
        if x2 <= x1 or y2 <= y1:
            continue
        if (y2 - y1) * scale < MIN_CANVAS_H:
            continue
        # YOLO 行仍以原图归一化，供审核图和后续统一的 letterbox 预处理共同复用。
        boxes.append({"line": (f"0 {(x1 + x2) / 2 / shot_w:.6f} " f"{(y1 + y2) / 2 / shot_h:.6f} " f"{(x2 - x1) / shot_w:.6f} " f"{(y2 - y1) / shot_h:.6f}"), "truncated": bool(card["truncated"])})

    if not min_cards <= len(boxes) <= max_cards:
        raise ValueError(f"{shot_path.name}: 有效卡片数 {len(boxes)} 不在 " f"{min_cards}–{max_cards} 范围内")

    out_path.parent.mkdir(parents=True, exist_ok=True)
    temporary = out_path.parent / f".{out_path.name}.{os.getpid()}.tmp"
    # 先完整写临时文件再替换，审计或训练进程不会读到只有部分标签行的样本。
    temporary.write_text("\n".join(box["line"] for box in boxes) + "\n", encoding="utf-8")
    temporary.replace(out_path)
    return {"shot": shot_path.name, "cards": len(boxes), "truncated": sum(box["truncated"] for box in boxes), "chrome_h_px": round(chrome_h, 3), "side_residual_px": round(side, 3), "width_spread": round(width_spread, 6), "lines": [box["line"] for box in boxes]}


def render_review(shot_path: Path, lines: list[str], destination: Path) -> None:
    """
    把原图归一化 YOLO 框画回截图，并保存为原图一半尺寸的人工审核图。
    """
    with Image.open(shot_path) as source:
        image = source.convert("RGB")
    width, height = image.size
    draw = ImageDraw.Draw(image)
    for index, line in enumerate(lines, 1):
        _, xc, yc, box_w, box_h = (float(value) for value in line.split())
        x1 = (xc - box_w / 2) * width
        y1 = (yc - box_h / 2) * height
        x2 = (xc + box_w / 2) * width
        y2 = (yc + box_h / 2) * height
        draw.rectangle((x1, y1, x2, y2), outline=(255, 60, 60), width=6)
        draw.text((x1 + 10, y1 + 10), str(index), fill=(255, 60, 60))
    destination.parent.mkdir(parents=True, exist_ok=True)
    image.resize((max(1, width // 2), max(1, height // 2)), Image.Resampling.LANCZOS).save(destination)


def main() -> int:
    """
    运行单样本标签入口；标准数据集路径会先取得全局数据集锁。
    """
    parser = argparse.ArgumentParser(description="DOM CSS 卡片框转换为原图 YOLO 标签")
    parser.add_argument("shot", type=Path)
    parser.add_argument("meta", type=Path)
    parser.add_argument("label", type=Path)
    parser.add_argument("--review", type=Path)
    parser.add_argument("--min-cards", type=int, default=1)
    parser.add_argument("--max-cards", type=int, default=15)
    parser.add_argument("--max-width-spread", type=float, default=0.02)
    parser.add_argument("--force", action="store_true")
    args = parser.parse_args()

    directories = [args.shot.parent, args.meta.parent, args.label.parent]
    if args.review:
        directories.append(args.review.parent)
    roots = {root for directory in directories if (root := managed_dataset_root(directory)) is not None}
    if len(roots) > 1:
        parser.error("输入和输出不能跨越多个数据集目录")

    # 非标准目录用于独立调试时无需加锁；只要任一路径属于数据集，就保护整组读写与审核图生成。
    lock_handles = acquire_dataset_lock(roots.pop()) if roots else []
    try:
        summary = convert(args.shot, args.meta, args.label, min_cards=args.min_cards, max_cards=args.max_cards, max_width_spread=args.max_width_spread, force=args.force)
        if args.review:
            render_review(args.shot, summary.pop("lines"), args.review)
        else:
            summary.pop("lines")
    finally:
        release_locks(lock_handles)
    print(json.dumps(summary, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
