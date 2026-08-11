#!/usr/bin/env python3
"""Prepare Label Studio data, train the spatial model, export and verify ONNX."""

from __future__ import annotations

import argparse
import csv
import hashlib
import json
import math
import os
import random
import shutil
import struct
import tempfile
from io import BytesIO
from pathlib import Path
from typing import Any


INPUT_SIZE = 416
CATEGORY_NAME = "main_post"
GRID_SIZE = 26
EXPECTED_OUTPUT_SHAPE = (1, 6, GRID_SIZE, GRID_SIZE)
IMAGE_NET_MEAN = (0.485, 0.456, 0.406)
IMAGE_NET_STD = (0.229, 0.224, 0.225)
NARROW_WINDOW_WIDTH_RATIO = (3040, 3456)
NARROW_WINDOW_HEIGHT_RATIO = (1940, 1976)


def read_json(path: Path) -> dict[str, Any]:
    try:
        value = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        raise ValueError(f"无法读取 JSON：{path}: {error}") from error
    if not isinstance(value, dict):
        raise ValueError(f"JSON 顶层必须是对象：{path}")
    return value


def write_json(path: Path, value: object) -> None:
    path.write_text(
        json.dumps(value, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def png_size(path: Path) -> tuple[int, int]:
    with path.open("rb") as source:
        header = source.read(24)
    if len(header) != 24 or header[:8] != b"\x89PNG\r\n\x1a\n" or header[12:16] != b"IHDR":
        raise ValueError(f"只接受有效 PNG 原图：{path}")
    width, height = struct.unpack(">II", header[16:24])
    if width <= 0 or height <= 0:
        raise ValueError(f"PNG 尺寸无效：{path}")
    return width, height


def resolve_source(images_directory: Path, file_name: str) -> Path:
    relative = Path(file_name)
    candidates: list[Path] = []
    if not relative.is_absolute() and ".." not in relative.parts:
        candidates.append(images_directory / relative)
    candidates.append(images_directory / relative.name)
    for candidate in candidates:
        if candidate.is_file():
            return candidate
    raise ValueError(f"找不到 COCO 图片：{file_name}")


def read_groups(path: Path | None) -> dict[str, tuple[str, str | None]]:
    if path is None:
        return {}
    with path.open("r", encoding="utf-8-sig", newline="") as source:
        reader = csv.DictReader(source)
        required = {"file_name", "group_id"}
        if not reader.fieldnames or not required.issubset(reader.fieldnames):
            raise ValueError("分组 CSV 必须包含 file_name,group_id，可选 split")
        result: dict[str, tuple[str, str | None]] = {}
        for line_number, row in enumerate(reader, start=2):
            file_name = (row.get("file_name") or "").strip()
            group_id = (row.get("group_id") or "").strip()
            split = (row.get("split") or "").strip() or None
            if not file_name or not group_id:
                raise ValueError(f"分组 CSV 第 {line_number} 行缺少 file_name 或 group_id")
            if split not in {None, "train", "val"}:
                raise ValueError(f"分组 CSV 第 {line_number} 行 split 只能是 train/val/空")
            if file_name in result:
                raise ValueError(f"分组 CSV 出现重复 file_name：{file_name}")
            result[file_name] = (group_id, split)
    return result


def stable_split(group_id: str, seed: int, val_ratio: float) -> str:
    digest = hashlib.sha256(f"{seed}:{group_id}".encode("utf-8")).digest()
    fraction = int.from_bytes(digest[:8], "big") / 2**64
    return "val" if fraction < val_ratio else "train"


def normalized_bbox(annotation: dict[str, Any], width: int, height: int) -> list[float]:
    bbox = annotation.get("bbox")
    if not isinstance(bbox, list) or len(bbox) != 4:
        raise ValueError(f"标注 {annotation.get('id')} 的 bbox 必须是 COCO xywh 四元组")
    try:
        x, y, box_width, box_height = (float(value) for value in bbox)
    except (TypeError, ValueError) as error:
        raise ValueError(f"标注 {annotation.get('id')} 的 bbox 不是数值") from error
    if not all(math.isfinite(value) for value in (x, y, box_width, box_height)):
        raise ValueError(f"标注 {annotation.get('id')} 的 bbox 含非有限值")
    if x < 0 or y < 0 or box_width <= 0 or box_height <= 0:
        raise ValueError(f"标注 {annotation.get('id')} 的 bbox 范围无效")
    epsilon = 1e-6
    if x + box_width > width + epsilon or y + box_height > height + epsilon:
        raise ValueError(f"标注 {annotation.get('id')} 的 bbox 超出原图")
    return [x, y, box_width, box_height]


def save_prepared_png(
    source: Path,
    destination: Path,
    crop_rect: tuple[int, int, int, int] | None,
    Image: Any,
    ImageCms: Any,
    srgb_profile: Any,
    srgb_profile_bytes: bytes,
) -> None:
    try:
        with Image.open(source) as opened:
            opened.load()
            image = (
                opened.crop(
                    (
                        crop_rect[0],
                        crop_rect[1],
                        crop_rect[0] + crop_rect[2],
                        crop_rect[1] + crop_rect[3],
                    )
                )
                if crop_rect
                else opened
            )
            embedded_profile = opened.info.get("icc_profile")
            if embedded_profile:
                source_profile = ImageCms.ImageCmsProfile(BytesIO(embedded_profile))
                prepared = ImageCms.profileToProfile(
                    image,
                    source_profile,
                    srgb_profile,
                    outputMode="RGB",
                )
            else:
                prepared = image.convert("RGB")
            prepared.save(
                destination,
                format="PNG",
                icc_profile=srgb_profile_bytes,
            )
    except (OSError, ImageCms.PyCMSError) as error:
        raise ValueError(f"图片转换为 sRGB 失败：{source}: {error}") from error


def dataset_counts(
    records: list[dict[str, Any]],
    annotations_by_image: dict[int, list[dict[str, Any]]],
) -> dict[str, float | int]:
    positives = sum(bool(annotations_by_image[record["id"]]) for record in records)
    negatives = len(records) - positives
    return {
        "images": len(records),
        "positives": positives,
        "negatives": negatives,
        "negativeRatio": negatives / len(records) if records else 0.0,
    }


def prepare_dataset(args: argparse.Namespace) -> None:
    annotations_path = args.annotations.resolve()
    images_directory = args.images.resolve()
    output = args.output.resolve()
    if output.exists():
        raise ValueError(f"输出目录已存在；为避免覆盖请换新目录：{output}")
    if not 0 < args.val_ratio < 1:
        raise ValueError("--val-ratio 必须在 0 和 1 之间")
    if not 0 <= args.min_negative_ratio < 1:
        raise ValueError("--min-negative-ratio 必须在 0 和 1 之间")
    crop_rect = tuple(args.crop_rect) if args.crop_rect else None
    if crop_rect and (
        crop_rect[0] < 0
        or crop_rect[1] < 0
        or crop_rect[2] <= 0
        or crop_rect[3] <= 0
    ):
        raise ValueError("--crop-rect 必须是非负 x/y 和正数 width/height")
    try:
        from PIL import Image, ImageCms
    except ImportError as error:
        raise RuntimeError("准备数据需要 Pillow 和 ImageCms") from error
    srgb_profile = ImageCms.createProfile("sRGB")
    srgb_profile_bytes = ImageCms.ImageCmsProfile(srgb_profile).tobytes()

    source = read_json(annotations_path)
    categories = source.get("categories")
    if (
        not isinstance(categories, list)
        or len(categories) != 1
        or categories[0].get("name") != CATEGORY_NAME
    ):
        raise ValueError(f"COCO 必须且只能包含一个类别：{CATEGORY_NAME}")
    source_category_id = categories[0].get("id")

    images = source.get("images")
    annotations = source.get("annotations")
    if not isinstance(images, list) or not images:
        raise ValueError("COCO images 不能为空")
    if not isinstance(annotations, list):
        raise ValueError("COCO annotations 必须是数组")

    groups = read_groups(args.groups.resolve() if args.groups else None)
    image_records: list[dict[str, Any]] = []
    source_paths: dict[int, Path] = {}
    seen_image_ids: set[int] = set()
    seen_file_names: set[str] = set()
    group_explicit_splits: dict[str, str] = {}
    ungrouped_images: list[str] = []
    inferred_image_dimensions: list[str] = []

    for image in images:
        image_id = image.get("id")
        file_name = image.get("file_name")
        if not isinstance(image_id, int) or image_id < 0 or image_id in seen_image_ids:
            raise ValueError(f"COCO image id 必须是唯一非负整数：{image_id}")
        if not isinstance(file_name, str) or not file_name or file_name in seen_file_names:
            raise ValueError(f"COCO file_name 必须是唯一非空字符串：{file_name}")
        seen_image_ids.add(image_id)
        seen_file_names.add(file_name)

        source_path = resolve_source(images_directory, file_name)
        width, height = png_size(source_path)
        declared_width = image.get("width")
        declared_height = image.get("height")
        if declared_width is None and declared_height is None:
            inferred_image_dimensions.append(file_name)
        elif declared_width != width or declared_height != height:
            raise ValueError(
                f"COCO 与 PNG 尺寸不一致：{file_name}，"
                f"COCO={declared_width}x{declared_height}，PNG={width}x{height}"
            )
        if crop_rect and (
            crop_rect[0] + crop_rect[2] > width
            or crop_rect[1] + crop_rect[3] > height
        ):
            raise ValueError(
                f"--crop-rect 超出图片：{file_name}，"
                f"crop={crop_rect}，PNG={width}x{height}"
            )

        group_value = groups.get(file_name) or groups.get(Path(file_name).name)
        if group_value is None:
            if args.require_groups:
                raise ValueError(f"分组 CSV 缺少图片：{file_name}")
            group_id, explicit_split = f"image:{file_name}", None
            ungrouped_images.append(file_name)
        else:
            group_id, explicit_split = group_value
        if explicit_split:
            previous = group_explicit_splits.get(group_id)
            if previous and previous != explicit_split:
                raise ValueError(f"同一 group_id 不能跨 train/val：{group_id}")
            group_explicit_splits[group_id] = explicit_split

        image_records.append(
            {
                "id": image_id,
                "sourceFileName": file_name,
                "file_name": f"{image_id:08d}-{source_path.name}",
                "sourceWidth": width,
                "sourceHeight": height,
                "width": crop_rect[2] if crop_rect else width,
                "height": crop_rect[3] if crop_rect else height,
                "groupId": group_id,
            }
        )
        source_paths[image_id] = source_path

    annotations_by_image: dict[int, list[dict[str, Any]]] = {
        image_id: [] for image_id in seen_image_ids
    }
    seen_annotation_ids: set[int] = set()
    for annotation in annotations:
        annotation_id = annotation.get("id")
        image_id = annotation.get("image_id")
        if not isinstance(annotation_id, int) or annotation_id in seen_annotation_ids:
            raise ValueError(f"COCO annotation id 必须是唯一整数：{annotation_id}")
        if image_id not in annotations_by_image:
            raise ValueError(f"标注 {annotation_id} 引用了不存在的 image_id：{image_id}")
        if annotation.get("category_id") != source_category_id:
            raise ValueError(f"标注 {annotation_id} 不是 {CATEGORY_NAME} 类别")
        seen_annotation_ids.add(annotation_id)
        image_record = next(record for record in image_records if record["id"] == image_id)
        bbox = normalized_bbox(
            annotation,
            image_record["sourceWidth"],
            image_record["sourceHeight"],
        )
        if crop_rect:
            x, y, box_width, box_height = bbox
            crop_x, crop_y, crop_width, crop_height = crop_rect
            epsilon = 1e-6
            if (
                x < crop_x - epsilon
                or y < crop_y - epsilon
                or x + box_width > crop_x + crop_width + epsilon
                or y + box_height > crop_y + crop_height + epsilon
            ):
                raise ValueError(
                    f"标注 {annotation_id} 的框不完全位于 --crop-rect 内"
                )
            bbox = [x - crop_x, y - crop_y, box_width, box_height]
        annotations_by_image[image_id].append(
            {
                "bbox": bbox,
                "area": bbox[2] * bbox[3],
                "iscrowd": 0,
                "segmentation": (
                    [] if crop_rect else annotation.get("segmentation", [])
                ),
            }
        )
        if len(annotations_by_image[image_id]) > 1:
            raise ValueError(
                f"图片 {image_record['sourceFileName']} 有多个 main_post 框；每张图最多一个"
            )

    group_splits: dict[str, str] = {}
    for record in image_records:
        group_id = record["groupId"]
        group_splits[group_id] = group_explicit_splits.get(group_id) or stable_split(
            group_id,
            args.seed,
            args.val_ratio,
        )
        record["split"] = group_splits[group_id]

    split_records = {
        split: [record for record in image_records if record["split"] == split]
        for split in ("train", "val")
    }
    for split, records in split_records.items():
        counts = dataset_counts(records, annotations_by_image)
        if not records:
            raise ValueError(f"{split} 集为空；请在分组 CSV 中显式指定 split")
        if counts["positives"] == 0 or counts["negatives"] == 0:
            raise ValueError(f"{split} 集必须同时包含正例和零框负例")
        if counts["negativeRatio"] < args.min_negative_ratio:
            raise ValueError(
                f"{split} 集负例比例 {counts['negativeRatio']:.1%} "
                f"低于要求 {args.min_negative_ratio:.1%}"
            )

    output.parent.mkdir(parents=True, exist_ok=True)
    temporary = Path(
        tempfile.mkdtemp(prefix=f".{output.name}-", dir=output.parent)
    )
    try:
        (temporary / "annotations").mkdir()
        for split, records in split_records.items():
            image_directory = temporary / f"{split}2017"
            image_directory.mkdir()
            coco_images = []
            coco_annotations = []
            next_annotation_id = 1
            for record in sorted(records, key=lambda value: value["id"]):
                destination = image_directory / record["file_name"]
                save_prepared_png(
                    source_paths[record["id"]],
                    destination,
                    crop_rect,
                    Image,
                    ImageCms,
                    srgb_profile,
                    srgb_profile_bytes,
                )
                coco_images.append(
                    {
                        "id": record["id"],
                        "file_name": record["file_name"],
                        "width": record["width"],
                        "height": record["height"],
                    }
                )
                for annotation in annotations_by_image[record["id"]]:
                    coco_annotations.append(
                        {
                            "id": next_annotation_id,
                            "image_id": record["id"],
                            "category_id": 1,
                            **annotation,
                        }
                    )
                    next_annotation_id += 1
            write_json(
                temporary / "annotations" / f"instances_{split}2017.json",
                {
                    "info": source.get("info", {}),
                    "licenses": source.get("licenses", []),
                    "images": coco_images,
                    "annotations": coco_annotations,
                    "categories": [{"id": 1, "name": CATEGORY_NAME}],
                },
            )

        manifest = {
            "schemaVersion": 2,
            "sourceAnnotations": {
                "file": str(annotations_path),
                "sha256": sha256(annotations_path),
                "inferredImageDimensions": inferred_image_dimensions,
            },
            "sourceGroups": (
                {
                    "file": str(args.groups.resolve()),
                    "sha256": sha256(args.groups.resolve()),
                }
                if args.groups
                else None
            ),
            "category": CATEGORY_NAME,
            "imagePreparation": {
                "colorSpace": "sRGB",
                "embeddedProfilePolicy": "convert-to-sRGB; missing-profile-assumed-sRGB",
                "cropRectXYWH": list(crop_rect) if crop_rect else None,
            },
            "split": {
                "seed": args.seed,
                "validationRatio": args.val_ratio,
                "minimumNegativeRatio": args.min_negative_ratio,
                "groups": len(group_splits),
                "ungroupedImages": len(ungrouped_images),
            },
            "train": dataset_counts(split_records["train"], annotations_by_image),
            "val": dataset_counts(split_records["val"], annotations_by_image),
            "images": [
                {
                    "sourceFileName": record["sourceFileName"],
                    "preparedFileName": record["file_name"],
                    "sourceSize": [record["sourceWidth"], record["sourceHeight"]],
                    "preparedSize": [record["width"], record["height"]],
                    "groupId": record["groupId"],
                    "split": record["split"],
                }
                for record in sorted(image_records, key=lambda value: value["id"])
            ],
        }
        write_json(temporary / "dataset-manifest.json", manifest)
        temporary.rename(output)
    except BaseException:
        shutil.rmtree(temporary, ignore_errors=True)
        raise

    print(
        json.dumps(
            {
                "output": str(output),
                "train": manifest["train"],
                "val": manifest["val"],
                "groups": manifest["split"]["groups"],
                "ungroupedImages": manifest["split"]["ungroupedImages"],
                "inferredImageDimensions": len(inferred_image_dimensions),
            },
            ensure_ascii=False,
            indent=2,
        )
    )


def validate_prepared_dataset(path: Path) -> Path:
    dataset = path.resolve()
    required = (
        dataset / "annotations" / "instances_train2017.json",
        dataset / "annotations" / "instances_val2017.json",
        dataset / "train2017",
        dataset / "val2017",
        dataset / "dataset-manifest.json",
    )
    missing = [str(item) for item in required if not item.exists()]
    if missing:
        raise ValueError(f"训练数据目录不完整：{', '.join(missing)}")
    return dataset


def load_split_samples(dataset: Path, split: str) -> list[dict[str, Any]]:
    annotations = read_json(
        dataset / "annotations" / f"instances_{split}2017.json"
    )
    annotations_by_image: dict[int, list[dict[str, Any]]] = {
        image["id"]: [] for image in annotations["images"]
    }
    for annotation in annotations["annotations"]:
        annotations_by_image[annotation["image_id"]].append(annotation)
    samples = []
    for image in annotations["images"]:
        boxes = annotations_by_image[image["id"]]
        if len(boxes) > 1:
            raise ValueError(f"{image['file_name']} 有多个 main_post 框")
        samples.append(
            {
                "path": dataset / f"{split}2017" / image["file_name"],
                "bbox": boxes[0]["bbox"] if boxes else None,
            }
        )
    return samples


def training_window_crop_rect(
    source_width: int,
    source_height: int,
) -> tuple[int, int, int, int]:
    if source_width <= 0 or source_height <= 0:
        raise ValueError("训练增强图片尺寸必须大于 0")
    width_numerator, width_denominator = NARROW_WINDOW_WIDTH_RATIO
    height_numerator, height_denominator = NARROW_WINDOW_HEIGHT_RATIO
    crop_width = min(
        source_width,
        (
            source_width * width_numerator + width_denominator // 2
        ) // width_denominator,
    )
    crop_height = min(
        source_height,
        (
            source_height * height_numerator + height_denominator // 2
        ) // height_denominator,
    )
    return ((source_width - crop_width) // 2, 0, crop_width, crop_height)


def crop_bbox_to_window(
    bbox: list[float] | None,
    crop_rect: tuple[int, int, int, int],
) -> list[float] | None:
    if bbox is None:
        return None
    crop_x, crop_y, crop_width, crop_height = crop_rect
    x, y, width, height = bbox
    epsilon = 1e-6
    if (
        x < crop_x - epsilon
        or y < crop_y - epsilon
        or x + width > crop_x + crop_width + epsilon
        or y + height > crop_y + crop_height + epsilon
    ):
        return None
    return [x - crop_x, y - crop_y, width, height]


def interpolation_axis(source_size: int, destination_size: int, np: Any) -> tuple[Any, ...]:
    denominator = np.int64(2 * destination_size)
    destination = np.arange(destination_size, dtype=np.int64)
    numerators = (2 * destination + 1) * source_size - destination_size
    lower = np.floor_divide(numerators, denominator)
    upper_weight = numerators - lower * denominator
    clamped = (numerators <= 0) | (
        numerators >= (source_size - 1) * denominator
    )
    lower = np.clip(lower, 0, source_size - 1)
    upper = np.clip(lower + 1, 0, source_size - 1)
    upper_weight = np.where(clamped, 0, upper_weight)
    return lower, upper, upper_weight, denominator


def resize_bilinear_rgb(
    source: Any,
    destination_width: int,
    destination_height: int,
    np: Any,
) -> Any:
    source_height, source_width, channels = source.shape
    if channels != 3 or source_width <= 0 or source_height <= 0:
        raise ValueError("双线性缩放只接受非空 RGB 图像")
    x0, x1, x_weight, x_denominator = interpolation_axis(
        source_width,
        destination_width,
        np,
    )
    y0, y1, y_weight, y_denominator = interpolation_axis(
        source_height,
        destination_height,
        np,
    )
    source_int64 = source.astype(np.int64, copy=False)
    top = (
        source_int64[y0[:, None], x0[None, :]]
        * (x_denominator - x_weight)[None, :, None]
        + source_int64[y0[:, None], x1[None, :]]
        * x_weight[None, :, None]
    )
    bottom = (
        source_int64[y1[:, None], x0[None, :]]
        * (x_denominator - x_weight)[None, :, None]
        + source_int64[y1[:, None], x1[None, :]]
        * x_weight[None, :, None]
    )
    denominator = x_denominator * y_denominator
    resized = (
        top * (y_denominator - y_weight)[:, None, None]
        + bottom * y_weight[:, None, None]
        + denominator // 2
    ) // denominator
    return resized.astype(np.uint8)


def letterbox_rgb(image: Any, np: Any) -> tuple[Any, float, float]:
    image = image.convert("RGB")
    if image.width >= image.height:
        resized_width = INPUT_SIZE
        resized_height = max(1, image.height * INPUT_SIZE // image.width)
    else:
        resized_width = max(1, image.width * INPUT_SIZE // image.height)
        resized_height = INPUT_SIZE
    resized = resize_bilinear_rgb(
        np.asarray(image, dtype=np.uint8),
        resized_width,
        resized_height,
        np,
    )
    pixels = np.full((INPUT_SIZE, INPUT_SIZE, 3), 114, dtype=np.uint8)
    pixels[:resized_height, :resized_width] = resized
    return (
        pixels,
        resized_width / image.width,
        resized_height / image.height,
    )


def normalize_rgb(pixels: Any, np: Any) -> Any:
    pixels = pixels.astype(np.float32) / 255.0
    pixels = (
        pixels - np.asarray(IMAGE_NET_MEAN, dtype=np.float32)
    ) / np.asarray(IMAGE_NET_STD, dtype=np.float32)
    return np.ascontiguousarray(pixels.transpose(2, 0, 1), dtype=np.float32)


def preprocess_image(image: Any, Image: Any, np: Any) -> tuple[Any, float, float]:
    pixels, scale_x, scale_y = letterbox_rgb(image, np)
    return normalize_rgb(pixels, np), scale_x, scale_y


def select_device(torch: Any, requested: str) -> Any:
    if requested == "auto":
        if torch.backends.mps.is_available():
            requested = "mps"
        elif torch.cuda.is_available():
            requested = "cuda"
        else:
            requested = "cpu"
    if requested == "mps" and not torch.backends.mps.is_available():
        raise ValueError("当前 PyTorch 或 Mac 不支持 MPS")
    if requested == "cuda" and not torch.cuda.is_available():
        raise ValueError("当前环境没有可用 CUDA")
    return torch.device(requested)


def load_torch_checkpoint(torch: Any, path: Path) -> dict[str, Any]:
    try:
        checkpoint = torch.load(path, map_location="cpu", weights_only=False)
    except TypeError:
        checkpoint = torch.load(path, map_location="cpu")
    if not isinstance(checkpoint, dict) or "model" not in checkpoint:
        raise ValueError(f"不是本训练流水线生成的 checkpoint：{path}")
    return checkpoint


def move_optimizer_state(optimizer: Any, device: Any, torch: Any) -> None:
    for state in optimizer.state.values():
        for key, value in state.items():
            if torch.is_tensor(value):
                state[key] = value.to(device)


def cpu_copy(value: Any, torch: Any) -> Any:
    if torch.is_tensor(value):
        return value.detach().cpu()
    if isinstance(value, dict):
        return {key: cpu_copy(item, torch) for key, item in value.items()}
    if isinstance(value, list):
        return [cpu_copy(item, torch) for item in value]
    if isinstance(value, tuple):
        return tuple(cpu_copy(item, torch) for item in value)
    return value


def train(args: argparse.Namespace) -> None:
    dataset = validate_prepared_dataset(args.dataset)
    output = args.output.resolve()
    dataset_manifest_sha256 = sha256(dataset / "dataset-manifest.json")
    window_crop_augmentation = (
        {
            "version": 1,
            "anchor": "top-center",
            "widthRatio": list(NARROW_WINDOW_WIDTH_RATIO),
            "heightRatio": list(NARROW_WINDOW_HEIGHT_RATIO),
            "variantsPerImage": 2,
            "positiveOutsidePolicy": "skip",
        }
        if args.window_crop_augmentation
        else None
    )
    if args.batch_size <= 0 or args.epochs <= 0:
        raise ValueError("batch-size、epochs 必须大于 0")
    if args.learning_rate is not None and args.learning_rate <= 0:
        raise ValueError("learning-rate 必须大于 0")
    if args.patience < 1:
        raise ValueError("patience 必须大于 0")
    if "SSL_CERT_FILE" not in os.environ and Path("/etc/ssl/cert.pem").is_file():
        os.environ["SSL_CERT_FILE"] = "/etc/ssl/cert.pem"

    try:
        import numpy as np
        import torch
        from PIL import Image
        from torch.utils.data import DataLoader, Dataset

        from model import (
            BACKBONE_WEIGHTS,
            MainPostModel,
            keep_backbone_batch_norm_frozen,
            training_loss,
        )
    except ImportError as error:
        raise RuntimeError("请先安装 requirements.txt") from error

    random.seed(args.seed)
    np.random.seed(args.seed)
    torch.manual_seed(args.seed)
    device = select_device(torch, args.device)

    class MainPostDataset(Dataset):
        def __init__(self, split: str) -> None:
            self.samples = []
            for sample in load_split_samples(dataset, split):
                with Image.open(sample["path"]) as source:
                    source_width, source_height = source.size
                    if source_width <= 0 or source_height <= 0:
                        raise ValueError(f"图片尺寸无效：{sample['path']}")
                    crop_rects = [(0, 0, source_width, source_height)]
                    if split == "train" and args.window_crop_augmentation:
                        narrow_rect = training_window_crop_rect(
                            source_width,
                            source_height,
                        )
                        if narrow_rect != crop_rects[0]:
                            crop_rects.append(narrow_rect)
                    for crop_rect in crop_rects:
                        crop_x, crop_y, crop_width, crop_height = crop_rect
                        bbox = crop_bbox_to_window(sample["bbox"], crop_rect)
                        if sample["bbox"] is not None and bbox is None:
                            continue
                        variant = (
                            source
                            if crop_rect == crop_rects[0]
                            else source.crop(
                                (
                                    crop_x,
                                    crop_y,
                                    crop_x + crop_width,
                                    crop_y + crop_height,
                                )
                            )
                        )
                        pixels, scale_x, scale_y = letterbox_rgb(variant, np)
                        if bbox is None:
                            presence = 0.0
                            normalized_box = np.zeros(4, dtype=np.float32)
                        else:
                            x, y, width, height = bbox
                            presence = 1.0
                            normalized_box = np.asarray(
                                (
                                    (x + width / 2) * scale_x / INPUT_SIZE,
                                    (y + height / 2) * scale_y / INPUT_SIZE,
                                    width * scale_x / INPUT_SIZE,
                                    height * scale_y / INPUT_SIZE,
                                ),
                                dtype=np.float32,
                            )
                        self.samples.append((pixels, presence, normalized_box))

        def __len__(self) -> int:
            return len(self.samples)

        def __getitem__(self, index: int) -> tuple[Any, Any, Any]:
            pixels, presence, normalized_box = self.samples[index]
            return (
                torch.from_numpy(normalize_rgb(pixels, np)),
                torch.tensor(presence, dtype=torch.float32),
                torch.from_numpy(normalized_box),
            )

    generator = torch.Generator().manual_seed(args.seed)
    train_loader = DataLoader(
        MainPostDataset("train"),
        batch_size=args.batch_size,
        shuffle=True,
        num_workers=0,
        generator=generator,
    )
    val_loader = DataLoader(
        MainPostDataset("val"),
        batch_size=args.batch_size,
        shuffle=False,
        num_workers=0,
    )

    resume_path = args.resume.resolve() if args.resume else None
    if resume_path and resume_path.parent != output:
        raise ValueError("--resume 必须继续写入 checkpoint 所在目录")
    if resume_path and not (output / "best.pt").is_file():
        raise ValueError("--resume 需要同目录中已有 best.pt")
    resume_checkpoint = (
        load_torch_checkpoint(torch, resume_path) if resume_path else None
    )
    learning_rate = args.learning_rate if args.learning_rate is not None else 1e-4
    if resume_checkpoint and args.learning_rate is None:
        learning_rate = float(
            resume_checkpoint.get("training", {}).get("learningRate", learning_rate)
        )
    model = MainPostModel(
        pretrained=resume_checkpoint is None and not args.from_scratch
    ).to(device)
    optimizer = torch.optim.AdamW(
        model.parameters(),
        lr=learning_rate,
        weight_decay=1e-4,
    )
    start_epoch = 1
    stale_epochs = 0
    best_validation_loss = math.inf
    best_backbone_weights = None if args.from_scratch else BACKBONE_WEIGHTS
    if resume_checkpoint:
        if (
            resume_checkpoint.get("datasetManifestSha256")
            != dataset_manifest_sha256
        ):
            raise ValueError("--resume 只能继续同一份 prepared dataset")
        previous_training = resume_checkpoint.get("training", {})
        if previous_training.get("seed") != args.seed:
            raise ValueError("--resume 必须沿用 checkpoint 的 seed")
        if previous_training.get("batchSize") != args.batch_size:
            raise ValueError("--resume 必须沿用 checkpoint 的 batch-size")
        if (
            previous_training.get("windowCropAugmentation")
            != window_crop_augmentation
        ):
            raise ValueError("--resume 必须沿用 checkpoint 的窗口裁剪增强配置")
        if "dataLoaderGeneratorState" not in resume_checkpoint:
            raise ValueError("checkpoint 缺少恢复训练所需的 DataLoader 状态")
        model.load_state_dict(resume_checkpoint["model"], strict=True)
        optimizer.load_state_dict(resume_checkpoint["optimizer"])
        if args.learning_rate is not None:
            for parameter_group in optimizer.param_groups:
                parameter_group["lr"] = learning_rate
        move_optimizer_state(optimizer, device, torch)
        start_epoch = int(resume_checkpoint["epoch"]) + 1
        best_validation_loss = float(
            resume_checkpoint.get("bestValidationLoss", math.inf)
        )
        best_backbone_weights = resume_checkpoint.get("backboneWeights")
        stale_epochs = int(resume_checkpoint.get("staleEpochs", 0))
        generator.set_state(resume_checkpoint["dataLoaderGeneratorState"])
        if start_epoch > args.epochs:
            raise ValueError("epochs 必须大于 checkpoint 已完成的 epoch")

    def run_epoch(loader: Any, training: bool) -> dict[str, float]:
        model.train(training)
        if training:
            keep_backbone_batch_norm_frozen(model)
        totals = {"loss": 0.0, "objectness": 0.0, "box": 0.0, "giou": 0.0}
        count = 0
        with torch.set_grad_enabled(training):
            for images, presence, boxes in loader:
                images = images.to(device)
                presence = presence.to(device)
                boxes = boxes.to(device)
                if training:
                    optimizer.zero_grad(set_to_none=True)
                losses = training_loss(model(images), presence, boxes)
                if training:
                    losses["loss"].backward()
                    torch.nn.utils.clip_grad_norm_(model.parameters(), 5.0)
                    optimizer.step()
                batch_size = images.shape[0]
                count += batch_size
                for name in totals:
                    totals[name] += float(losses[name].detach().cpu()) * batch_size
        return {name: value / count for name, value in totals.items()}

    output.mkdir(parents=True, exist_ok=True)
    latest_path = output / "latest.pt"
    best_path = output / "best.pt"
    print(f"device={device.type} train={len(train_loader.dataset)} val={len(val_loader.dataset)}")
    for epoch in range(start_epoch, args.epochs + 1):
        train_metrics = run_epoch(train_loader, training=True)
        validation_metrics = run_epoch(val_loader, training=False)
        if not all(
            math.isfinite(value)
            for value in (*train_metrics.values(), *validation_metrics.values())
        ):
            raise RuntimeError("训练出现非有限 loss，已停止且不覆盖 best.pt")
        improved = validation_metrics["loss"] < best_validation_loss - 1e-6
        if improved:
            best_validation_loss = validation_metrics["loss"]
            stale_epochs = 0
        else:
            stale_epochs += 1
        checkpoint = {
            "schemaVersion": 2,
            "architecture": "mobilenet_v3_small_shared_objectness_head_v3",
            "backboneWeights": best_backbone_weights,
            "datasetManifestSha256": dataset_manifest_sha256,
            "epoch": epoch,
            "bestValidationLoss": best_validation_loss,
            "staleEpochs": stale_epochs,
            "dataLoaderGeneratorState": generator.get_state(),
            "model": cpu_copy(model.state_dict(), torch),
            "optimizer": cpu_copy(optimizer.state_dict(), torch),
            "training": {
                "seed": args.seed,
                "inputSize": INPUT_SIZE,
                "batchSize": args.batch_size,
                "learningRate": float(optimizer.param_groups[0]["lr"]),
                "windowCropAugmentation": window_crop_augmentation,
            },
        }
        torch.save(checkpoint, latest_path)
        if improved:
            torch.save(checkpoint, best_path)
        print(
            json.dumps(
                {
                    "epoch": epoch,
                    "train": train_metrics,
                    "val": validation_metrics,
                    "best": improved,
                },
                ensure_ascii=False,
            )
        )
        if stale_epochs >= args.patience:
            print(f"early-stop: validation loss 连续 {args.patience} 轮未改善")
            break
    print(f"best={best_path} latest={latest_path}")


def export_onnx(args: argparse.Namespace) -> None:
    checkpoint_path = args.checkpoint.resolve()
    output = args.output.resolve()
    if not checkpoint_path.is_file():
        raise ValueError(f"找不到 checkpoint：{checkpoint_path}")
    try:
        import numpy as np
        import onnx
        import onnxruntime as ort
        import torch
        import torchvision

        from model import MainPostModel
    except ImportError as error:
        raise RuntimeError("请先安装 requirements.txt") from error

    checkpoint = load_torch_checkpoint(torch, checkpoint_path)
    model = MainPostModel(pretrained=False)
    model.load_state_dict(checkpoint["model"], strict=True)
    model.eval()
    dummy_input = torch.zeros(1, 3, INPUT_SIZE, INPUT_SIZE)
    with torch.no_grad():
        if tuple(model(dummy_input).shape) != EXPECTED_OUTPUT_SHAPE:
            raise ValueError("模型输出 shape 与部署合同不一致")

    output.parent.mkdir(parents=True, exist_ok=True)
    with torch.no_grad():
        torch.onnx.export(
            model,
            dummy_input,
            str(output),
            input_names=["images"],
            output_names=["predictions"],
            opset_version=17,
            dynamo=False,
        )

    onnx_model = onnx.load(str(output))
    default_opset = next(
        (item.version for item in onnx_model.opset_import if item.domain in {"", "ai.onnx"}),
        None,
    )
    if default_opset != 17:
        raise ValueError(f"ONNX opset 必须是 17，实际为 {default_opset}")
    metadata = {
        "main_post.architecture": checkpoint.get("architecture", "unknown"),
        "main_post.backbone_weights": checkpoint.get("backboneWeights") or "none",
        "main_post.source_checkpoint_sha256": sha256(checkpoint_path),
        "main_post.dataset_manifest_sha256": checkpoint.get(
            "datasetManifestSha256",
            "unknown",
        ),
        "main_post.torch_version": torch.__version__,
        "main_post.torchvision_version": torchvision.__version__,
        "main_post.window_crop_augmentation": json.dumps(
            checkpoint.get("training", {}).get("windowCropAugmentation"),
            separators=(",", ":"),
        ),
    }
    for key, value in metadata.items():
        item = onnx_model.metadata_props.add()
        item.key = key
        item.value = str(value)
    onnx.checker.check_model(onnx_model)
    onnx.save(onnx_model, str(output))
    torch_output = model(dummy_input).detach().cpu().numpy()
    session = ort.InferenceSession(
        str(output),
        providers=["CPUExecutionProvider"],
    )
    runtime_output = session.run(None, {"images": dummy_input.numpy()})[0]
    np.testing.assert_allclose(runtime_output, torch_output, rtol=1e-4, atol=1e-5)
    print(f"已导出并通过 ONNX checker：{output}")


def require_inference_dependencies() -> tuple[Any, Any, Any, Any]:
    try:
        import numpy as np
        import onnx
        import onnxruntime as ort
        from PIL import Image
    except ImportError as error:
        raise RuntimeError("验证需要 Pillow、numpy、onnx、onnxruntime") from error
    return Image, np, onnx, ort


def sigmoid(value: Any, np: Any) -> Any:
    return 1.0 / (1.0 + np.exp(-np.clip(value, -30, 30)))


def decode_top_detection(
    raw_output: Any,
    scale_x: float,
    scale_y: float,
    source_width: int,
    source_height: int,
    score_threshold: float,
    np: Any,
) -> dict[str, Any] | None:
    if tuple(raw_output.shape) != EXPECTED_OUTPUT_SHAPE:
        raise ValueError(
            f"ONNX 输出必须是 {EXPECTED_OUTPUT_SHAPE}，实际为 {tuple(raw_output.shape)}"
        )
    confidence = float(sigmoid(raw_output[0, 5, 0, 0], np))
    if confidence <= score_threshold:
        return None

    localization = sigmoid(raw_output[0, 0], np)
    flat_index = int(localization.argmax())
    cell_y, cell_x = divmod(flat_index, GRID_SIZE)

    offset_x, offset_y, width, height = sigmoid(
        raw_output[0, 1:5, cell_y, cell_x],
        np,
    )
    center_x = (cell_x + float(offset_x)) / GRID_SIZE * INPUT_SIZE
    center_y = (cell_y + float(offset_y)) / GRID_SIZE * INPUT_SIZE
    box_width = float(width) * INPUT_SIZE
    box_height = float(height) * INPUT_SIZE
    box = np.asarray(
        (
            (center_x - box_width / 2) / scale_x,
            (center_y - box_height / 2) / scale_y,
            (center_x + box_width / 2) / scale_x,
            (center_y + box_height / 2) / scale_y,
        ),
        dtype=np.float32,
    )
    box[[0, 2]] = box[[0, 2]].clip(0, source_width)
    box[[1, 3]] = box[[1, 3]].clip(0, source_height)
    if box[2] <= box[0] or box[3] <= box[1]:
        return None
    return {
        "bbox": [float(value) for value in box],
        "confidence": confidence,
    }


def box_iou(first: list[float], second: list[float]) -> float:
    left = max(first[0], second[0])
    top = max(first[1], second[1])
    right = min(first[2], second[2])
    bottom = min(first[3], second[3])
    intersection = max(0.0, right - left) * max(0.0, bottom - top)
    first_area = max(0.0, first[2] - first[0]) * max(0.0, first[3] - first[1])
    second_area = max(0.0, second[2] - second[0]) * max(0.0, second[3] - second[1])
    union = first_area + second_area - intersection
    return intersection / union if union else 0.0


def percentile(values: list[float], fraction: float) -> float | None:
    if not values:
        return None
    ordered = sorted(values)
    index = min(len(ordered) - 1, math.ceil(fraction * len(ordered)) - 1)
    return ordered[index]


def binary_auc(positives: list[float], negatives: list[float]) -> float | None:
    if not positives or not negatives:
        return None
    wins = sum(
        1.0 if positive > negative else 0.5 if positive == negative else 0.0
        for positive in positives
        for negative in negatives
    )
    return wins / (len(positives) * len(negatives))


def confidence_logit_name(architecture: str) -> str:
    if architecture == "mobilenet_v3_small_shared_objectness_head_v3":
        return "maximum_objectness_logit"
    if architecture == "mobilenet_v3_small_presence_spatial_head":
        return "presence_logit"
    return "confidence_logit"


def verify_onnx(args: argparse.Namespace) -> None:
    model_path = args.model.resolve()
    dataset = validate_prepared_dataset(args.dataset)
    if not model_path.is_file():
        raise ValueError(f"找不到 ONNX：{model_path}")
    if not 0 <= args.score_threshold <= 1:
        raise ValueError("score threshold 必须在 0 和 1 之间")

    Image, np, onnx, ort = require_inference_dependencies()
    onnx_model = onnx.load(str(model_path))
    onnx.checker.check_model(onnx_model)
    model_metadata = {
        item.key: item.value for item in onnx_model.metadata_props
    }
    architecture = model_metadata.get("main_post.architecture", "unknown")
    confidence_name = confidence_logit_name(architecture)
    session = ort.InferenceSession(
        str(model_path),
        providers=["CPUExecutionProvider"],
    )
    if len(session.get_inputs()) != 1:
        raise ValueError("ONNX 必须只有一个输入")
    model_input = session.get_inputs()[0]
    if len(session.get_outputs()) != 1:
        raise ValueError("ONNX 必须只有一个输出")
    model_output = session.get_outputs()[0]
    if list(model_input.shape) != [1, 3, INPUT_SIZE, INPUT_SIZE]:
        raise ValueError(f"ONNX 输入必须固定为 [1,3,416,416]：{model_input.shape}")
    zero_output = session.run(
        None,
        {model_input.name: np.zeros((1, 3, INPUT_SIZE, INPUT_SIZE), dtype=np.float32)},
    )
    if len(zero_output) != 1 or tuple(zero_output[0].shape) != EXPECTED_OUTPUT_SHAPE:
        raise ValueError(f"ONNX 输出必须固定为 {EXPECTED_OUTPUT_SHAPE}")
    if not np.isfinite(zero_output[0]).all():
        raise ValueError("ONNX 输出包含非有限值")

    validation = read_json(dataset / "annotations" / "instances_val2017.json")
    annotations_by_image: dict[int, list[dict[str, Any]]] = {
        image["id"]: [] for image in validation["images"]
    }
    for annotation in validation["annotations"]:
        annotations_by_image[annotation["image_id"]].append(annotation)

    results = []
    edge_errors: list[list[float]] = []
    ious: list[float] = []
    forced_ious: list[float] = []
    positive_confidences: list[float] = []
    negative_confidences: list[float] = []
    positive_count = 0
    positive_misses = 0
    negative_count = 0
    false_positives = 0
    for image_record in validation["images"]:
        image_path = dataset / "val2017" / image_record["file_name"]
        with Image.open(image_path) as source:
            source_width, source_height = source.size
            tensor, scale_x, scale_y = preprocess_image(source, Image, np)
        raw_output = session.run(None, {model_input.name: tensor[None]})[0]
        confidence = float(sigmoid(raw_output[0, 5, 0, 0], np))
        detection = decode_top_detection(
            raw_output,
            scale_x,
            scale_y,
            source_width,
            source_height,
            args.score_threshold,
            np,
        )
        forced_detection = decode_top_detection(
            raw_output,
            scale_x,
            scale_y,
            source_width,
            source_height,
            -1,
            np,
        )
        ground_truth = annotations_by_image[image_record["id"]]
        item: dict[str, Any] = {
            "fileName": image_record["file_name"],
            "confidence": confidence,
            "detection": detection,
        }
        if ground_truth:
            positive_count += 1
            positive_confidences.append(confidence)
            x, y, width, height = ground_truth[0]["bbox"]
            expected = [x, y, x + width, y + height]
            item["expectedBbox"] = expected
            if forced_detection is not None:
                forced_overlap = box_iou(forced_detection["bbox"], expected)
                forced_ious.append(forced_overlap)
                item["forcedIou"] = forced_overlap
            if detection is None:
                positive_misses += 1
            else:
                errors = [
                    abs(actual - target)
                    for actual, target in zip(detection["bbox"], expected)
                ]
                overlap = box_iou(detection["bbox"], expected)
                edge_errors.append(errors)
                ious.append(overlap)
                item["edgeAbsoluteErrorsPixels"] = errors
                item["iou"] = overlap
        else:
            negative_count += 1
            negative_confidences.append(confidence)
            if detection is not None:
                false_positives += 1
        results.append(item)

    if positive_count == 0 or negative_count == 0:
        raise ValueError("验证集必须同时包含正例和零框负例")
    edge_means = (
        [
            sum(errors[index] for errors in edge_errors) / len(edge_errors)
            for index in range(4)
        ]
        if edge_errors
        else [None, None, None, None]
    )
    maximum_edge_errors = [max(errors) for errors in edge_errors]
    report = {
        "schemaVersion": 2,
        "modelSha256": sha256(model_path),
        "scoreThreshold": args.score_threshold,
        "validation": {
            "images": len(results),
            "positives": positive_count,
            "positiveMisses": positive_misses,
            "positiveDetectionRate": (positive_count - positive_misses) / positive_count,
            "negatives": negative_count,
            "negativeFalsePositives": false_positives,
            "negativeFalsePositiveRate": false_positives / negative_count,
            "objectnessAUC": binary_auc(
                positive_confidences,
                negative_confidences,
            ),
            "positiveConfidenceMedian": percentile(positive_confidences, 0.5),
            "negativeConfidenceMedian": percentile(negative_confidences, 0.5),
            "detectedPositiveMeanEdgeErrorPixels": {
                "xMin": edge_means[0],
                "yMin": edge_means[1],
                "xMax": edge_means[2],
                "yMax": edge_means[3],
            },
            "detectedPositiveP95MaxEdgeErrorPixels": percentile(
                maximum_edge_errors,
                0.95,
            ),
            "detectedPositiveMeanIoU": sum(ious) / len(ious) if ious else None,
            "forcedPositiveMeanIoU": (
                sum(forced_ious) / len(forced_ious) if forced_ious else None
            ),
            "forcedPositiveIoUAtLeast0_5Rate": (
                sum(overlap >= 0.5 for overlap in forced_ious) / positive_count
            ),
        },
        "samples": results,
    }
    manifest = {
        "schemaVersion": 2,
        "model": {
            "file": model_path.name,
            "format": "onnx",
            "sha256": sha256(model_path),
            "architecture": architecture,
            "metadata": model_metadata,
        },
        "input": {
            "name": model_input.name,
            "shape": [1, 3, INPUT_SIZE, INPUT_SIZE],
            "dtype": "float32",
            "layout": "NCHW",
            "channelOrder": "RGB",
            "sourceColorSpace": "sRGB",
            "resize": "deterministic-half-pixel-bilinear",
            "resizeCoordinate": (
                "((2 * destinationIndex + 1) * sourceSize - destinationSize) "
                "/ (2 * destinationSize)"
            ),
            "resizeBoundary": "clamp",
            "resizeRounding": "round-half-up",
            "resizeDimensions": {
                "ifSourceWidthGteHeight": {
                    "width": INPUT_SIZE,
                    "height": "max(1, floor(sourceHeight * 416 / sourceWidth))",
                },
                "otherwise": {
                    "width": "max(1, floor(sourceWidth * 416 / sourceHeight))",
                    "height": INPUT_SIZE,
                },
                "scaleX": "resizedWidth / sourceWidth",
                "scaleY": "resizedHeight / sourceHeight",
            },
            "letterboxAnchor": "top-left",
            "padValue": 114,
            "rescale": "value / 255",
            "mean": list(IMAGE_NET_MEAN),
            "standardDeviation": list(IMAGE_NET_STD),
        },
        "output": {
            "name": model_output.name,
            "shape": list(EXPECTED_OUTPUT_SHAPE),
            "dtype": "float32",
            "layout": [
                "objectness_logit",
                "dx_logit",
                "dy_logit",
                "width_logit",
                "height_logit",
                confidence_name,
            ],
            "grid": [GRID_SIZE, GRID_SIZE],
        },
        "postprocess": {
            "sigmoid": "1 / (1 + exp(-clamp(logit, -30, 30)))",
            "selection": (
                f"confidence = sigmoid({confidence_name}); "
                "cell = row-major argmax(sigmoid(objectness_logit))"
            ),
            "scoreThreshold": args.score_threshold,
            "thresholdComparison": "confidence > scoreThreshold",
            "maximumDetections": 1,
            "nms": "none",
            "decode": {
                "cell": "cellY = flatIndex // 26; cellX = flatIndex % 26",
                "centerX": "(cellX + sigmoid(dxLogit)) / 26 * 416",
                "centerY": "(cellY + sigmoid(dyLogit)) / 26 * 416",
                "width": "sigmoid(widthLogit) * 416",
                "height": "sigmoid(heightLogit) * 416",
                "modelXYXY": [
                    "centerX - width / 2",
                    "centerY - height / 2",
                    "centerX + width / 2",
                    "centerY + height / 2",
                ],
                "sourceXYXY": [
                    "clip(modelXMin / scaleX, 0, sourceWidth)",
                    "clip(modelYMin / scaleY, 0, sourceHeight)",
                    "clip(modelXMax / scaleX, 0, sourceWidth)",
                    "clip(modelYMax / scaleY, 0, sourceHeight)",
                ],
                "reject": "xMax <= xMin or yMax <= yMin",
            },
            "coordinateFormat": "xyxy",
            "coordinateSpace": "source-image physical pixels",
        },
    }
    report_path = (
        args.report.resolve()
        if args.report
        else model_path.with_suffix(".verification.json")
    )
    manifest_path = (
        args.manifest.resolve()
        if args.manifest
        else model_path.with_name("model-manifest.json")
    )
    report_path.parent.mkdir(parents=True, exist_ok=True)
    manifest_path.parent.mkdir(parents=True, exist_ok=True)
    write_json(report_path, report)
    write_json(manifest_path, manifest)
    print(
        json.dumps(
            {
                "report": str(report_path),
                "manifest": str(manifest_path),
                **report["validation"],
            },
            ensure_ascii=False,
            indent=2,
        )
    )


def parser() -> argparse.ArgumentParser:
    root = argparse.ArgumentParser(description=__doc__)
    commands = root.add_subparsers(dest="command", required=True)

    prepare = commands.add_parser("prepare", help="校验并分组 Label Studio COCO 导出")
    prepare.add_argument("--annotations", type=Path, required=True)
    prepare.add_argument("--images", type=Path, required=True)
    prepare.add_argument("--groups", type=Path)
    prepare.add_argument("--require-groups", action="store_true")
    prepare.add_argument("--output", type=Path, required=True)
    prepare.add_argument("--seed", type=int, default=20260728)
    prepare.add_argument("--val-ratio", type=float, default=0.2)
    prepare.add_argument("--min-negative-ratio", type=float, default=0.25)
    prepare.add_argument(
        "--crop-rect",
        type=int,
        nargs=4,
        metavar=("X", "Y", "WIDTH", "HEIGHT"),
        help="按原图左上原点像素裁剪，并同步平移 bbox",
    )
    prepare.set_defaults(handler=prepare_dataset)

    training = commands.add_parser("train", help="在 MPS/CPU/CUDA 训练单目标空间模型")
    training.add_argument("--dataset", type=Path, required=True)
    training.add_argument("--output", type=Path, required=True)
    training.add_argument("--batch-size", type=int, default=8)
    training.add_argument("--epochs", type=int, default=50)
    training.add_argument(
        "--learning-rate",
        type=float,
        help="新训练默认 1e-4；恢复训练默认沿用 checkpoint",
    )
    training.add_argument("--patience", type=int, default=10)
    training.add_argument(
        "--device",
        choices=("auto", "mps", "cpu", "cuda"),
        default="auto",
    )
    training.add_argument("--seed", type=int, default=20260728)
    training.add_argument("--resume", type=Path)
    training.add_argument("--from-scratch", action="store_true")
    training.add_argument(
        "--window-crop-augmentation",
        action="store_true",
        help="仅对训练集增加一个顶部居中窄窗口视图",
    )
    training.set_defaults(handler=train)

    exporting = commands.add_parser("export", help="导出固定 416、opset 17 ONNX")
    exporting.add_argument("--checkpoint", type=Path, required=True)
    exporting.add_argument("--output", type=Path, required=True)
    exporting.set_defaults(handler=export_onnx)

    verify = commands.add_parser("verify", help="用 ONNX Runtime CPU 评估固定验证集")
    verify.add_argument("--model", type=Path, required=True)
    verify.add_argument("--dataset", type=Path, required=True)
    verify.add_argument("--score-threshold", type=float, default=0.5)
    verify.add_argument("--report", type=Path)
    verify.add_argument("--manifest", type=Path)
    verify.set_defaults(handler=verify_onnx)
    return root


def main() -> None:
    args = parser().parse_args()
    try:
        args.handler(args)
    except (ValueError, RuntimeError, OSError) as error:
        raise SystemExit(f"错误：{error}") from error


if __name__ == "__main__":
    main()
