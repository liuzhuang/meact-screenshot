"""
Shared integrity checks for one collected dataset sample.
"""

import hashlib
import json
import math
import os
from pathlib import Path

from PIL import Image

# 标识文件只声明受管数据集的格式和版本，不承担样本内容签名或用户身份认证。
DATASET_MARKER = ".feed-card-dataset.json"
DATASET_IDENTITY = {"format": "feed-card-dataset", "version": 1}


def validate_dataset_marker(root: Path) -> None:
    """
    要求标识为普通 JSON 文件，且内容与当前格式和版本完全一致。
    """

    marker = root / DATASET_MARKER
    if marker.is_symlink() or not marker.is_file():
        raise ValueError(f"缺少有效的数据集标识文件: {marker}")
    try:
        identity = json.loads(marker.read_text(encoding="utf-8"))
    except (json.JSONDecodeError, OSError) as error:
        raise ValueError(f"数据集标识文件无效: {marker}") from error
    if identity != DATASET_IDENTITY:
        raise ValueError(f"数据集标识内容无效: {marker}")


def ensure_dataset_marker(root: Path) -> None:
    """
    校验已有标识，或通过同目录临时文件原子创建新标识。
    """

    marker = root / DATASET_MARKER
    if marker.exists() or marker.is_symlink():
        validate_dataset_marker(root)
        return
    root.mkdir(parents=True, exist_ok=True)
    temporary = root / f".{DATASET_MARKER}.{os.getpid()}.tmp"
    try:
        temporary.write_text(json.dumps(DATASET_IDENTITY, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        temporary.replace(marker)
    except BaseException:
        temporary.unlink(missing_ok=True)
        raise


def artifact_paths(root: Path, stem: str) -> tuple[Path, ...]:
    """
    按 validate_sample 的固定参数顺序返回截图、元数据、标签和审核图路径。
    """

    return (root / "raw" / "shots" / f"{stem}.png", root / "raw" / "shots" / f"{stem}.json", root / "raw" / "labels" / f"{stem}.txt", root / "review" / f"{stem}.png")


def validate_png(path: Path) -> tuple[int, int]:
    """
    使用 Pillow 校验 PNG 结构，并返回文件中声明的像素宽高。
    """

    with Image.open(path) as image:
        image_format = image.format
        size = image.size
        image.verify()
    if image_format != "PNG":
        raise ValueError(f"{path.name}: 文件内容不是 PNG")
    return size


def validate_label(path: Path) -> str:
    """
    校验单类别 YOLO 标签的五列格式、有限归一化坐标和图片边界。
    """

    lines = path.read_text(encoding="utf-8").splitlines()
    if not lines or any(not line.strip() for line in lines):
        raise ValueError(f"{path.name}: YOLO 标签为空或包含空行")
    for line_number, line in enumerate(lines, 1):
        parts = line.split()
        if len(parts) != 5 or parts[0] != "0":
            raise ValueError(f"{path.name}:{line_number}: YOLO 标签格式无效")
        try:
            x_center, y_center, width, height = map(float, parts[1:])
        except ValueError as error:
            raise ValueError(f"{path.name}:{line_number}: YOLO 坐标不是数字") from error
        values = (x_center, y_center, width, height)
        if not all(math.isfinite(value) for value in values):
            raise ValueError(f"{path.name}:{line_number}: YOLO 坐标不是有限数")
        if not (0 <= x_center <= 1 and 0 <= y_center <= 1 and 0 < width <= 1 and 0 < height <= 1):
            raise ValueError(f"{path.name}:{line_number}: YOLO 坐标超出范围")
        # 标签写入时保留六位小数，边缘框允许 1e-5 的舍入误差，但不放宽中心点和尺寸范围。
        tolerance = 0.00001
        if x_center - width / 2 < -tolerance or x_center + width / 2 > 1 + tolerance or y_center - height / 2 < -tolerance or y_center + height / 2 > 1 + tolerance:
            raise ValueError(f"{path.name}:{line_number}: YOLO 框超出图片")
    return "\n".join(lines)


def validate_sample(paths: tuple[Path, ...]) -> tuple[str, str]:
    """
    校验四件套关联关系；审核图只验证 PNG 与半尺寸，不核对框的绘制内容。
    """

    shot_path, meta_path, label_path, review_path = paths
    shot_size = validate_png(shot_path)
    # SHA-256 用于发现截图与元数据错配和重复样本，不是带密钥的真实性证明。
    shot_hash = hashlib.sha256(shot_path.read_bytes()).hexdigest()
    meta = json.loads(meta_path.read_text(encoding="utf-8"))
    capture = meta["capture"]
    if capture["shotSha256"] != shot_hash:
        raise ValueError(f"{shot_path.name}: 截图哈希与元数据不一致")
    if capture["shotSize"] != list(shot_size):
        raise ValueError(f"{shot_path.name}: 截图尺寸与元数据不一致")
    labels = validate_label(label_path)
    review_size = validate_png(review_path)
    # render_review 对原图宽高分别向下取半，并保证极小图片每边至少保留 1 px。
    expected_review_size = (max(1, shot_size[0] // 2), max(1, shot_size[1] // 2))
    if review_size != expected_review_size:
        raise ValueError(f"{review_path.name}: 审核图尺寸无效")
    return shot_hash, labels


def environment_matches(meta: dict, *, width: int | None = None, height: int | None = None, zoom: int | None = None, theme: str | None = None) -> bool:
    """
    只比较调用方指定的采集环境维度，未指定的维度不参与筛选。
    """

    capture = meta["capture"]
    # outerWidth 和 outerHeight 来自浏览器逻辑尺寸，按最近整数与矩阵档位比较。
    return not ((width is not None and round(float(meta["outerWidth"])) != width) or (height is not None and round(float(meta["outerHeight"])) != height) or (zoom is not None and int(capture["browserZoomPercent"]) != zoom) or (theme is not None and meta["theme"] != theme))
