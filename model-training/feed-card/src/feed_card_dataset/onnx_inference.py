#!/usr/bin/env python3
"""
Run an exported one-class YOLO ONNX or CoreML model on a browser screenshot.
"""

import argparse
import ast
import json
import sys
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw

from .letterbox import CANVAS_H, CANVAS_W, letterbox, to_source_box


Box = tuple[float, float, float, float]
Candidate = tuple[Box, float]
EXPECTED_INPUT_SHAPE = [1, 3, CANVAS_H, CANVAS_W]
EXPECTED_CLASS_NAME = "content_block"
COREML_PADDING_TOLERANCE = 1e-6


def _runtime_module():
    try:
        import onnxruntime as ort
    except ImportError as error:
        raise RuntimeError(
            "ONNX 推理依赖未安装，请先运行 python -m pip install -e '.[train]'"
        ) from error
    return ort


def _create_session(model: Path):
    ort = _runtime_module()
    available = ort.get_available_providers()
    providers = [
        provider
        for provider in ("CoreMLExecutionProvider", "CPUExecutionProvider")
        if provider in available
    ]
    if not providers:
        raise RuntimeError("ONNX Runtime 没有可用的执行提供器")
    try:
        return ort.InferenceSession(str(model), providers=providers)
    except Exception as error:
        # CoreML 可能已注册但在模型编译阶段不可用；CPU 是同一模型的确定性安全回退。
        if providers == ["CoreMLExecutionProvider", "CPUExecutionProvider"]:
            try:
                return ort.InferenceSession(
                    str(model),
                    providers=["CPUExecutionProvider"],
                )
            except Exception as fallback_error:
                raise RuntimeError(
                    f"ONNX Runtime 初始化失败: {fallback_error}"
                ) from fallback_error
        raise RuntimeError(f"ONNX Runtime 初始化失败: {error}") from error


def _coreml_module():
    try:
        import coremltools as coreml
    except ImportError as error:
        raise RuntimeError(
            "CoreML 推理依赖未安装，请先运行 python -m pip install -e '.[train]'"
        ) from error
    return coreml


def _coreml_class_names(spec) -> list[str]:
    raw_names = spec.description.metadata.userDefined.get("names")
    try:
        names = ast.literal_eval(raw_names) if raw_names else None
    except (SyntaxError, ValueError) as error:
        raise ValueError("CoreML 元数据 names 无法解析") from error
    if not isinstance(names, dict) or not names:
        raise ValueError("CoreML 元数据缺少类别 names")
    ordered = []
    for index in range(len(names)):
        value = names.get(index, names.get(str(index)))
        if not isinstance(value, str) or not value:
            raise ValueError("CoreML 元数据类别编号不连续")
        ordered.append(value)
    return ordered


def _coreml_nms_label_count(spec) -> int:
    if not spec.HasField("pipeline") or not spec.pipeline.models:
        raise ValueError("CoreML 模型没有内置 NMS pipeline")
    nms_model = spec.pipeline.models[-1]
    if not nms_model.HasField("nonMaximumSuppression"):
        raise ValueError("CoreML pipeline 最后一层不是 NMS")
    labels = nms_model.nonMaximumSuppression.stringClassLabels.vector
    return len(labels)


def _load_coreml_model(model: Path):
    coreml = _coreml_module()
    spec = coreml.models.utils.load_spec(str(model))
    feature = spec.description.input[0]
    if not feature.type.HasField("imageType"):
        raise ValueError("CoreML 输入必须是图片")
    image_type = feature.type.imageType
    if [1, 3, image_type.height, image_type.width] != EXPECTED_INPUT_SHAPE:
        actual = [1, 3, image_type.height, image_type.width]
        raise ValueError(f"CoreML 输入形状 {actual}，预期 {EXPECTED_INPUT_SHAPE}")

    contract = {
        "trainedClassNames": _coreml_class_names(spec),
        "nmsClassLabelCount": _coreml_nms_label_count(spec),
    }
    errors = []
    for unit_name in ("CPU_AND_NE", "CPU_ONLY"):
        compute_unit = getattr(coreml.ComputeUnit, unit_name)
        try:
            loaded = coreml.models.MLModel(str(model), compute_units=compute_unit)
            return loaded, contract, f"CoreML:{unit_name}"
        except Exception as error:
            errors.append(f"{unit_name}: {error}")
    raise RuntimeError("CoreML 模型初始化失败: " + "; ".join(errors))


def decode_predictions(output: np.ndarray, conf: float) -> list[Candidate]:
    """
    Decode the exported one-class YOLO tensor into canvas xyxy boxes.
    """
    if not 0 <= conf <= 1:
        raise ValueError("conf 必须在 0 和 1 之间")
    predictions = np.asarray(output, dtype=np.float32)
    if predictions.ndim != 3 or predictions.shape[0] != 1:
        raise ValueError(f"ONNX 输出形状无效: {list(predictions.shape)}")
    predictions = predictions[0]
    if predictions.shape[0] == 5:
        predictions = predictions.T
    elif predictions.shape[1] != 5:
        raise ValueError(
            f"ONNX 输出必须是单类别 YOLO 的 5 个通道: {list(output.shape)}"
        )

    candidates = []
    for xc, yc, width, height, score in predictions:
        values = (xc, yc, width, height, score)
        if not np.isfinite(values).all() or score < conf or width <= 0 or height <= 0:
            continue
        candidates.append(
            (
                (
                    float(xc - width / 2),
                    float(yc - height / 2),
                    float(xc + width / 2),
                    float(yc + height / 2),
                ),
                float(score),
            )
        )
    return candidates


def box_iou(left: Box, right: Box) -> float:
    intersection_w = max(0.0, min(left[2], right[2]) - max(left[0], right[0]))
    intersection_h = max(0.0, min(left[3], right[3]) - max(left[1], right[1]))
    intersection = intersection_w * intersection_h
    left_area = max(0.0, left[2] - left[0]) * max(0.0, left[3] - left[1])
    right_area = max(0.0, right[2] - right[0]) * max(0.0, right[3] - right[1])
    union = left_area + right_area - intersection
    return intersection / union if union > 0 else 0.0


def non_max_suppression(candidates: list[Candidate], iou: float) -> list[Candidate]:
    """
    Keep the highest-scoring box from each overlapping one-class cluster.
    """
    if not 0 <= iou <= 1:
        raise ValueError("iou 必须在 0 和 1 之间")
    remaining = sorted(candidates, key=lambda candidate: candidate[1], reverse=True)
    kept = []
    # ponytail: O(n²) 只处理 conf 过滤后的少量单类候选；候选量显著增长时换向量化 NMS。
    while remaining:
        selected = remaining.pop(0)
        kept.append(selected)
        remaining = [
            candidate
            for candidate in remaining
            if box_iou(selected[0], candidate[0]) <= iou
        ]
    return kept


def is_complete(box: Box, width: int, height: int, tolerance: float) -> bool:
    if tolerance < 0:
        raise ValueError("edge-tolerance 不能小于 0")
    x1, y1, x2, y2 = box
    return (
        x1 > tolerance
        and y1 > tolerance
        and x2 < width - tolerance
        and y2 < height - tolerance
    )


def _clip_box(box: Box, width: int, height: int) -> Box:
    x1, y1, x2, y2 = box
    return (
        min(max(x1, 0.0), float(width)),
        min(max(y1, 0.0), float(height)),
        min(max(x2, 0.0), float(width)),
        min(max(y2, 0.0), float(height)),
    )


def _run_onnx(model: Path, canvas: Image.Image, conf: float, iou: float):
    session = _create_session(model)
    inputs = session.get_inputs()
    if len(inputs) != 1 or list(inputs[0].shape) != EXPECTED_INPUT_SHAPE:
        actual = [list(item.shape) for item in inputs]
        raise ValueError(f"ONNX 输入形状 {actual}，预期 {[EXPECTED_INPUT_SHAPE]}")
    tensor = np.ascontiguousarray(
        np.asarray(canvas, dtype=np.float32).transpose(2, 0, 1)[None, ...]
        / 255.0
    )
    outputs = session.run(None, {inputs[0].name: tensor})
    if not outputs:
        raise ValueError("ONNX 模型没有输出")
    candidates = decode_predictions(outputs[0], conf)
    detections = [
        (box, score, 0, EXPECTED_CLASS_NAME)
        for box, score in non_max_suppression(candidates, iou)
    ]
    return {
        "backend": "onnx",
        "provider": session.get_providers()[0],
        "candidatesAfterConfidence": len(candidates),
        "detections": detections,
    }


def _run_coreml(model: Path, canvas: Image.Image, conf: float, iou: float):
    loaded, contract, provider = _load_coreml_model(model)
    outputs = loaded.predict(
        {
            "image": canvas,
            "confidenceThreshold": conf,
            "iouThreshold": iou,
        }
    )
    if "coordinates" not in outputs or "confidence" not in outputs:
        raise ValueError("CoreML 模型缺少 coordinates 或 confidence 输出")
    coordinates = np.asarray(outputs["coordinates"], dtype=np.float32)
    confidence = np.asarray(outputs["confidence"], dtype=np.float32)
    if coordinates.ndim != 2 or coordinates.shape[1] != 4:
        raise ValueError(f"CoreML coordinates 输出形状无效: {list(coordinates.shape)}")
    if confidence.ndim != 2 or confidence.shape[0] != coordinates.shape[0]:
        raise ValueError(f"CoreML confidence 输出形状无效: {list(confidence.shape)}")
    if not np.isfinite(coordinates).all() or not np.isfinite(confidence).all():
        raise ValueError("CoreML 输出包含非有限数值")

    class_names = contract["trainedClassNames"]
    if class_names != [EXPECTED_CLASS_NAME]:
        raise ValueError(
            f"CoreML 训练类别 {class_names}，预期 {[EXPECTED_CLASS_NAME]}"
        )
    trained_class_count = len(class_names)
    confidence_columns = confidence.shape[1]
    if confidence_columns < trained_class_count:
        raise ValueError(
            f"CoreML confidence 只有 {confidence_columns} 列，少于训练类别数 {trained_class_count}"
        )
    padded = confidence[:, trained_class_count:]
    padded_max = float(np.max(np.abs(padded))) if padded.size else 0.0
    expected_padded_columns = ((trained_class_count + 79) // 80) * 80
    padding_expected = (
        confidence_columns == expected_padded_columns
        and confidence_columns > trained_class_count
    )
    padding_valid = (
        contract["nmsClassLabelCount"] == confidence_columns
        and padded_max <= COREML_PADDING_TOLERANCE
        and (confidence_columns == trained_class_count or padding_expected)
    )
    class_padding = {
        "trainedClassCount": trained_class_count,
        "confidenceColumns": confidence_columns,
        "nmsClassLabelCount": contract["nmsClassLabelCount"],
        "paddingColumns": confidence_columns - trained_class_count,
        "paddingExpected": padding_expected,
        "paddingRule": (
            "coreml_nms_multiple_of_80" if padding_expected else "none"
        ),
        "paddedConfidenceMax": round(padded_max, 8),
        "valid": padding_valid,
    }
    if not padding_valid:
        raise ValueError(
            "CoreML 类别填充校验失败: "
            + json.dumps(class_padding, ensure_ascii=False)
        )

    trained_confidence = confidence[:, :trained_class_count]
    detections = []
    for coordinate, scores in zip(coordinates, trained_confidence, strict=True):
        class_index = int(np.argmax(scores))
        score = float(scores[class_index])
        if score < conf:
            continue
        xc, yc, width, height = coordinate * np.array(
            [CANVAS_W, CANVAS_H, CANVAS_W, CANVAS_H],
            dtype=np.float32,
        )
        if width <= 0 or height <= 0:
            continue
        detections.append(
            (
                (
                    float(xc - width / 2),
                    float(yc - height / 2),
                    float(xc + width / 2),
                    float(yc + height / 2),
                ),
                score,
                class_index,
                class_names[class_index],
            )
        )
    return {
        "backend": "coreml",
        "provider": provider,
        "candidatesAfterConfidence": len(detections),
        "detections": detections,
        "coremlClassPadding": class_padding,
    }


def predict_image(
    model: Path,
    image: Path,
    output: Path,
    *,
    conf: float = 0.15,
    iou: float = 0.3,
    edge_tolerance: float = 4.0,
) -> dict:
    if model.is_symlink():
        raise ValueError(f"模型不存在或不安全: {model}")
    if model.suffix.lower() == ".onnx" and model.is_file():
        backend = "onnx"
    elif model.suffix.lower() == ".mlpackage" and model.is_dir():
        backend = "coreml"
    else:
        raise ValueError(f"模型必须是 ONNX 文件或 CoreML .mlpackage 目录: {model}")
    if image.is_symlink() or not image.is_file():
        raise ValueError(f"输入图片不存在或不安全: {image}")
    if output.suffix.lower() != ".png":
        raise ValueError("--out 必须是 PNG 文件")
    if output.is_symlink() or output.with_suffix(".json").is_symlink():
        raise ValueError("输出文件不能是符号链接")
    model = model.resolve()
    image = image.resolve()
    output = output.resolve()
    report_path = output.with_suffix(".json")
    if output in {model, image} or report_path in {model, image}:
        raise ValueError("输出不能覆盖模型或输入图片")

    with Image.open(image) as source_image:
        source = source_image.convert("RGB")
        canvas, meta = letterbox(source_image)
    inference = (
        _run_onnx(model, canvas, conf, iou)
        if backend == "onnx"
        else _run_coreml(model, canvas, conf, iou)
    )
    detections = inference.pop("detections")

    draw = ImageDraw.Draw(source)
    rendered = []
    for index, (canvas_box, score, class_index, class_name) in enumerate(detections, 1):
        restored = to_source_box(canvas_box, meta)
        complete = is_complete(
            restored,
            meta.src_w,
            meta.src_h,
            edge_tolerance,
        )
        source_box = _clip_box(restored, meta.src_w, meta.src_h)
        color = (255, 60, 60) if complete else (128, 128, 128)
        draw.rectangle(source_box, outline=color, width=4)
        draw.text(
            (source_box[0] + 8, source_box[1] + 8),
            f"{index} {score:.2f}" + ("" if complete else " partial"),
            fill=color,
        )
        rendered.append(
            {
                "index": index,
                "score": round(score, 6),
                "classIndex": class_index,
                "className": class_name,
                "canvasBox": [round(value, 3) for value in canvas_box],
                "sourceBox": [round(value, 3) for value in source_box],
                "accepted": complete,
            }
        )

    output.parent.mkdir(parents=True, exist_ok=True)
    source.save(output)
    report = {
        "status": "predicted",
        "model": str(model),
        "image": str(image),
        "annotatedImage": str(output),
        "resultJson": str(report_path),
        "conf": conf,
        "iou": iou,
        "edgeTolerance": edge_tolerance,
        "detectionsAfterNms": len(detections),
        "accepted": sum(item["accepted"] for item in rendered),
        "detections": rendered,
        **inference,
    }
    report_path.write_text(
        json.dumps(report, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )
    return report


def main() -> int:
    parser = argparse.ArgumentParser(
        description="使用 ONNX 或 CoreML 检测真实截图并输出原图坐标和审核图"
    )
    parser.add_argument("model", type=Path)
    parser.add_argument("image", type=Path)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--conf", type=float, default=0.15)
    parser.add_argument("--iou", type=float, default=0.3)
    parser.add_argument("--edge-tolerance", type=float, default=4.0)
    args = parser.parse_args()
    try:
        report = predict_image(
            args.model,
            args.image,
            args.out,
            conf=args.conf,
            iou=args.iou,
            edge_tolerance=args.edge_tolerance,
        )
    except (OSError, RuntimeError, TypeError, ValueError) as error:
        print(
            json.dumps(
                {"status": "error", "error": str(error)},
                ensure_ascii=False,
            ),
            file=sys.stderr,
        )
        return 2
    print(json.dumps(report, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
