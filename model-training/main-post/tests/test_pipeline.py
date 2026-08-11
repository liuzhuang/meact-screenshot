#!/usr/bin/env python3

from __future__ import annotations

import json
import struct
import subprocess
import tempfile
import zlib
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
PIPELINE = ROOT / "pipeline.py"


def write_png(path: Path, width: int = 80, height: int = 60) -> None:
    def chunk(kind: bytes, data: bytes) -> bytes:
        return (
            struct.pack(">I", len(data))
            + kind
            + data
            + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
        )

    rows = b"".join(b"\x00" + b"\xff\xff\xff" * width for _ in range(height))
    path.write_bytes(
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
        + chunk(b"IDAT", zlib.compress(rows))
        + chunk(b"IEND", b"")
    )


def run_prepare(
    case: Path,
    annotations: dict[str, object],
    extra_arguments: list[str] | None = None,
) -> subprocess.CompletedProcess[str]:
    images = case / "images"
    images.mkdir()
    for index in range(1, 5):
        write_png(images / f"shot-{index}.png")
    annotation_path = case / "result.json"
    annotation_path.write_text(json.dumps(annotations), encoding="utf-8")
    groups = case / "groups.csv"
    groups.write_text(
        "file_name,group_id,split\n"
        "shot-1.png,session-a,train\n"
        "shot-2.png,session-b,train\n"
        "shot-3.png,session-c,val\n"
        "shot-4.png,session-d,val\n",
        encoding="utf-8",
    )
    arguments = [
            "python3",
            str(PIPELINE),
            "prepare",
            "--annotations",
            str(annotation_path),
            "--images",
            str(images),
            "--groups",
            str(groups),
            "--require-groups",
            "--output",
            str(case / "prepared"),
        ]
    arguments.extend(extra_arguments or [])
    return subprocess.run(
        arguments,
        check=False,
        capture_output=True,
        text=True,
    )


def coco(duplicate_box: bool = False) -> dict[str, object]:
    annotations = [
        {"id": 1, "image_id": 1, "category_id": 7, "bbox": [5, 6, 60, 40]},
        {"id": 2, "image_id": 3, "category_id": 7, "bbox": [4, 5, 60, 40]},
    ]
    if duplicate_box:
        annotations.append(
            {"id": 3, "image_id": 1, "category_id": 7, "bbox": [6, 7, 50, 30]}
        )
    images = [
            {"id": index, "file_name": f"shot-{index}.png", "width": 80, "height": 60}
            for index in range(1, 5)
        ]
    images[-1].pop("width")
    images[-1].pop("height")
    return {
        "images": images,
        "annotations": annotations,
        "categories": [{"id": 7, "name": "main_post"}],
    }


with tempfile.TemporaryDirectory() as directory:
    case = Path(directory)
    result = run_prepare(case, coco())
    assert result.returncode == 0, result.stderr
    prepared = case / "prepared"
    manifest = json.loads((prepared / "dataset-manifest.json").read_text())
    assert manifest["train"]["images"] == 2
    assert manifest["train"]["negatives"] == 1
    assert manifest["val"]["images"] == 2
    assert manifest["val"]["negatives"] == 1
    assert manifest["sourceAnnotations"]["inferredImageDimensions"] == ["shot-4.png"]
    assert manifest["sourceGroups"]["file"].endswith("groups.csv")
    assert len(manifest["sourceGroups"]["sha256"]) == 64
    train = json.loads(
        (prepared / "annotations" / "instances_train2017.json").read_text()
    )
    assert train["categories"] == [{"id": 1, "name": "main_post"}]
    assert len(list((prepared / "train2017").glob("*.png"))) == 2

with tempfile.TemporaryDirectory() as directory:
    invalid = run_prepare(Path(directory), coco(duplicate_box=True))
    assert invalid.returncode != 0
    assert "每张图最多一个" in invalid.stderr

with tempfile.TemporaryDirectory() as directory:
    case = Path(directory)
    cropped = run_prepare(
        case,
        coco(),
        ["--crop-rect", "2", "3", "75", "55"],
    )
    assert cropped.returncode == 0, cropped.stderr
    prepared = case / "prepared"
    manifest = json.loads((prepared / "dataset-manifest.json").read_text())
    assert manifest["imagePreparation"]["colorSpace"] == "sRGB"
    assert manifest["imagePreparation"]["cropRectXYWH"] == [2, 3, 75, 55]
    train = json.loads(
        (prepared / "annotations" / "instances_train2017.json").read_text()
    )
    assert train["images"][0]["width"] == 75
    assert train["images"][0]["height"] == 55
    assert train["annotations"][0]["bbox"] == [3.0, 3.0, 60.0, 40.0]

print("main_post_pipeline: ok")
