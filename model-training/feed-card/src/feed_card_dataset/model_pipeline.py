#!/usr/bin/env python3
"""
Thin Ultralytics entrypoints for training, evaluation, and model export.
"""

import argparse
import json
import re
import sys
from pathlib import Path

from .dataset_integrity import validate_label, validate_png
from .letterbox import CANVAS_H, CANVAS_W


EXPECTED_INPUT_SHAPE = [1, 3, CANVAS_H, CANVAS_W]
GROUP_VAL = re.compile(r"splits/val_[a-z0-9-]+\.txt")
VALIDATION_PROVENANCE = {"dom_holdout", "manual_independent"}


def _yolo_class():
    try:
        from ultralytics import YOLO
    except ImportError as error:
        raise RuntimeError(
            "训练依赖未安装，请先运行 python -m pip install -e '.[train]'"
        ) from error
    return YOLO


def _read_data_yaml(data: Path, root: Path) -> tuple[str, str]:
    lines = data.read_text(encoding="utf-8").splitlines()
    if (
        len(lines) != 6
        or not lines[0].startswith("path: ")
        or lines[1] != "train: images/train"
        or not lines[2].startswith("val: ")
        or lines[3:5] != ["names:", "  0: content_block"]
        or not lines[5].startswith("validationProvenance: ")
    ):
        raise ValueError(f"data.yaml 结构无效: {data}")
    try:
        configured_root = Path(json.loads(lines[0].removeprefix("path: ")))
    except (json.JSONDecodeError, TypeError) as error:
        raise ValueError(f"data.yaml path 无效: {data}") from error
    if not configured_root.is_absolute() or configured_root.resolve() != root:
        raise ValueError(f"data.yaml path 必须指向当前训练快照: {root}")
    val = lines[2].removeprefix("val: ")
    if val != "images/val" and GROUP_VAL.fullmatch(val) is None:
        raise ValueError(f"data.yaml val 无效: {val}")
    provenance = lines[5].removeprefix("validationProvenance: ")
    if provenance not in VALIDATION_PROVENANCE:
        raise ValueError(f"data.yaml validationProvenance 无效: {provenance}")
    return val, provenance


def validate_training_dataset(data: Path, *, require_train: bool = True) -> Path:
    """
    Validate the fixed prepared layout before handing it to Ultralytics.
    """

    if data.is_symlink() or data.parent.is_symlink() or not data.is_file():
        raise ValueError(f"data.yaml 不存在或不安全: {data}")
    data = data.resolve()
    root = data.parent
    val, _ = _read_data_yaml(data, root)
    validated_images = {}
    splits = ("train", "val") if require_train else ("val",)
    for split in splits:
        images = root / "images" / split
        labels = root / "labels" / split
        if images.is_symlink() or labels.is_symlink():
            raise ValueError(f"{split} 目录不能是符号链接")
        image_paths = sorted(images.glob("*.png"))
        label_paths = sorted(labels.glob("*.txt"))
        if not image_paths:
            raise ValueError(f"{split} 没有 PNG 图片")
        image_stems = {path.stem for path in image_paths}
        label_stems = {path.stem for path in label_paths}
        if image_stems != label_stems:
            raise ValueError(f"{split} 图片与标签文件名不一致")
        for image_path in image_paths:
            if image_path.is_symlink():
                raise ValueError(f"训练图片不能是符号链接: {image_path}")
            if validate_png(image_path) != (CANVAS_W, CANVAS_H):
                raise ValueError(
                    f"{image_path.name}: 训练图片必须是 "
                    f"{CANVAS_W}×{CANVAS_H}"
                )
            label_path = labels / f"{image_path.stem}.txt"
            if label_path.is_symlink():
                raise ValueError(f"训练标签不能是符号链接: {label_path}")
            validate_label(label_path)
        validated_images[split] = {path.resolve() for path in image_paths}
    if val != "images/val":
        val_list = root / val
        if val_list.is_symlink() or not val_list.is_file():
            raise ValueError(f"分组验证清单不存在或不安全: {val_list}")
        entries = val_list.read_text(encoding="utf-8").splitlines()
        if not entries or any(not entry.strip() for entry in entries):
            raise ValueError(f"分组验证清单为空或包含空行: {val_list}")
        selected = []
        for entry in entries:
            image_path = Path(entry)
            if not image_path.is_absolute() or image_path.is_symlink():
                raise ValueError(f"分组验证图片路径不安全: {entry}")
            selected.append(image_path.resolve())
        if len(selected) != len(set(selected)):
            raise ValueError(f"分组验证清单包含重复图片: {val_list}")
        unknown = set(selected) - validated_images["val"]
        if unknown:
            raise ValueError(f"分组验证清单引用了快照外图片: {min(unknown)}")
    return data


def train_model(
    data: Path,
    *,
    model: str = "yolov8n.pt",
    epochs: int = 150,
    batch: int = 8,
    device: str = "mps",
    patience: int = 30,
    scale: float = 0.55,
    project: Path = Path("runs/feed_detect"),
    name: str = "v1",
):
    data = validate_training_dataset(data)
    if epochs <= 0 or batch <= 0 or patience < 0 or not 0 <= scale < 1:
        raise ValueError("epochs、batch、patience 或 scale 参数无效")
    return _yolo_class()(model).train(
        data=str(data),
        epochs=epochs,
        imgsz=CANVAS_W,
        rect=True,
        batch=batch,
        device=device,
        patience=patience,
        mosaic=0.0,
        mixup=0.0,
        hsv_h=0.0,
        degrees=0.0,
        flipud=0.0,
        fliplr=0.0,
        scale=scale,
        translate=0.1,
        project=str(project.resolve()),
        name=name,
    )


def evaluate_model(
    weights: Path,
    data: Path,
    *,
    device: str = "mps",
):
    if weights.is_symlink() or not weights.is_file():
        raise ValueError(f"模型权重不存在或不安全: {weights}")
    weights = weights.resolve()
    data = validate_training_dataset(data, require_train=False)
    return _yolo_class()(str(weights)).val(
        data=str(data),
        imgsz=CANVAS_W,
        rect=True,
        device=device,
    )


def _onnx_shape(path: Path) -> list[int | str]:
    try:
        import onnx
    except ImportError as error:
        raise RuntimeError(
            "ONNX 依赖未安装，请先运行 python -m pip install -e '.[train]'"
        ) from error
    model = onnx.load(path)
    onnx.checker.check_model(model)
    dimensions = model.graph.input[0].type.tensor_type.shape.dim
    return [
        dimension.dim_value
        if dimension.dim_value
        else dimension.dim_param or "dynamic"
        for dimension in dimensions
    ]


def _coreml_module():
    if sys.version_info >= (3, 14):
        raise RuntimeError("CoreML 导出当前要求 Python 3.13 或更低版本")
    try:
        import coremltools as coreml
    except ImportError as error:
        raise RuntimeError(
            "CoreML 依赖未安装，请先运行 python -m pip install -e '.[train]'"
        ) from error
    return coreml


def _validate_coreml_shape(path: Path, coreml) -> None:
    feature = coreml.models.MLModel(str(path)).get_spec().description.input[0]
    if feature.type.HasField("imageType"):
        shape = [
            1,
            3,
            feature.type.imageType.height,
            feature.type.imageType.width,
        ]
    else:
        shape = list(feature.type.multiArrayType.shape)
    if shape != EXPECTED_INPUT_SHAPE:
        raise ValueError(
            f"CoreML 输入形状 {shape}，预期 {EXPECTED_INPUT_SHAPE}"
        )


def export_model(
    weights: Path,
    *,
    formats: tuple[str, ...] = ("onnx",),
) -> dict[str, str]:
    if weights.is_symlink() or not weights.is_file():
        raise ValueError(f"模型权重不存在或不安全: {weights}")
    weights = weights.resolve()
    if not formats or any(format_name not in {"onnx", "coreml"} for format_name in formats):
        raise ValueError("导出格式只支持 onnx 和 coreml")

    model = _yolo_class()(str(weights))
    exported = {}
    for format_name in dict.fromkeys(formats):
        if format_name == "onnx":
            output = Path(
                model.export(
                    format="onnx",
                    opset=17,
                    imgsz=(CANVAS_H, CANVAS_W),
                    nms=False,
                    simplify=False,
                )
            ).resolve()
            if not output.is_file():
                raise ValueError(f"ONNX 导出产物不存在: {output}")
            shape = _onnx_shape(output)
            if shape != EXPECTED_INPUT_SHAPE:
                raise ValueError(
                    f"ONNX 输入形状 {shape}，预期 {EXPECTED_INPUT_SHAPE}"
                )
        else:
            coreml = _coreml_module()
            output = Path(
                model.export(
                    format="coreml",
                    imgsz=(CANVAS_H, CANVAS_W),
                    nms=True,
                    conf=0.15,
                    iou=0.3,
                )
            ).resolve()
            if not output.exists():
                raise ValueError(f"CoreML 导出产物不存在: {output}")
            _validate_coreml_shape(output, coreml)
        exported[format_name] = str(output)
    return exported


def train_main() -> int:
    parser = argparse.ArgumentParser(description="使用固定 UI 检测配置训练 YOLOv8n")
    parser.add_argument("--data", type=Path, default=Path("feed_train/data.yaml"))
    parser.add_argument("--model", default="yolov8n.pt")
    parser.add_argument("--epochs", type=int, default=150)
    parser.add_argument("--batch", type=int, default=8)
    parser.add_argument("--device", default="mps")
    parser.add_argument("--patience", type=int, default=30)
    parser.add_argument("--scale", type=float, default=0.55)
    parser.add_argument("--project", type=Path, default=Path("runs/feed_detect"))
    parser.add_argument("--name", default="v1")
    args = parser.parse_args()
    try:
        result = train_model(
            args.data,
            model=args.model,
            epochs=args.epochs,
            batch=args.batch,
            device=args.device,
            patience=args.patience,
            scale=args.scale,
            project=args.project,
            name=args.name,
        )
    except (OSError, RuntimeError, TypeError, ValueError) as error:
        print(
            json.dumps(
                {"status": "error", "error": str(error)}, ensure_ascii=False
            ),
            file=sys.stderr,
        )
        return 2
    print(
        json.dumps(
            {
                "status": "trained",
                "run": str(getattr(result, "save_dir", args.project / args.name)),
            },
            ensure_ascii=False,
        )
    )
    return 0


def evaluate_main() -> int:
    parser = argparse.ArgumentParser(description="评估内容卡片检测模型")
    parser.add_argument("weights", type=Path)
    parser.add_argument("--data", type=Path, default=Path("feed_train/data.yaml"))
    parser.add_argument("--device", default="mps")
    args = parser.parse_args()
    try:
        metrics = evaluate_model(args.weights, args.data, device=args.device)
        box = metrics.box
        report = {
            "status": "evaluated",
            "validationProvenance": _read_data_yaml(
                args.data.resolve(), args.data.resolve().parent
            )[1],
            "precision": float(box.mp),
            "recall": float(box.mr),
            "mAP50": float(box.map50),
            "mAP50-95": float(box.map),
        }
    except (OSError, RuntimeError, TypeError, ValueError) as error:
        print(
            json.dumps(
                {"status": "error", "error": str(error)}, ensure_ascii=False
            ),
            file=sys.stderr,
        )
        return 2
    print(json.dumps(report, ensure_ascii=False, indent=2))
    return 0


def export_main() -> int:
    parser = argparse.ArgumentParser(description="导出并校验 ONNX 或 CoreML 模型")
    parser.add_argument("weights", type=Path)
    parser.add_argument(
        "--format",
        choices=("onnx", "coreml", "both"),
        default="onnx",
    )
    args = parser.parse_args()
    formats = (
        ("onnx", "coreml") if args.format == "both" else (args.format,)
    )
    try:
        exported = export_model(args.weights, formats=formats)
    except (OSError, RuntimeError, TypeError, ValueError) as error:
        print(
            json.dumps(
                {"status": "error", "error": str(error)}, ensure_ascii=False
            ),
            file=sys.stderr,
        )
        return 2
    print(
        json.dumps(
            {"status": "exported", "artifacts": exported},
            ensure_ascii=False,
            indent=2,
        )
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(train_main())
