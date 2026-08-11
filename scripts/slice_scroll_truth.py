#!/usr/bin/env python3
"""Create deterministic overlapping scroll frames from an independent full-page truth image."""

from __future__ import annotations

import argparse
import json
import tempfile
from datetime import datetime, timezone
from pathlib import Path

from PIL import Image


def slice_case(case_directory: Path, frame_height: int, step: int, scale: float) -> dict[str, object]:
    truth_path = case_directory / "truth.png"
    if frame_height <= 0 or step <= 0 or step >= frame_height or scale <= 0:
        raise ValueError("frame-height、step、scale 必须为正数，且 step 必须小于 frame-height")

    with Image.open(truth_path) as source:
        truth = source.copy()
    if truth.height <= frame_height:
        raise ValueError("truth.png 必须高于单帧")

    frames_directory = case_directory / "frames"
    existing = list(frames_directory.glob("*.png")) if frames_directory.exists() else []
    if existing:
        raise ValueError(f"frames 目录已有 {len(existing)} 张图片，拒绝覆盖")
    frames_directory.mkdir(parents=True, exist_ok=True)

    last_top = truth.height - frame_height
    offsets = list(range(0, last_top + 1, step))
    if offsets[-1] != last_top:
        offsets.append(last_top)

    manifest = []
    physical_offsets = []
    for index, top in enumerate(offsets):
        filename = f"frame_{index:03d}.png"
        truth.crop((0, top, truth.width, top + frame_height)).save(frames_directory / filename)
        physical_offset = 0 if index == 0 else top - offsets[index - 1]
        physical_offsets.append(physical_offset)
        manifest.append(
            {
                "index": index,
                "filename": filename,
                "offset": top,
                "physicalOffset": physical_offset,
                "allowsOffsetStabilization": True,
                "width": truth.width,
                "height": frame_height,
            }
        )

    capture = {
        "createdAt": datetime.now(timezone.utc).isoformat(),
        "directoryName": case_directory.name,
        "frameCount": len(offsets),
        "resultFilename": "result.png",
        "scale": scale,
    }
    (case_directory / "manifest.json").write_text(
        json.dumps(manifest, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )
    (case_directory / "capture.json").write_text(
        json.dumps(capture, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )
    return {
        "truthSize": {"width": truth.width, "height": truth.height},
        "frameSize": {"width": truth.width, "height": frame_height},
        "frameOffsets": offsets,
        "physicalOffsets": physical_offsets,
    }


def self_check() -> None:
    with tempfile.TemporaryDirectory() as temporary:
        case_directory = Path(temporary)
        Image.new("RGB", (5, 11), "white").save(case_directory / "truth.png")
        result = slice_case(case_directory, frame_height=4, step=3, scale=1)
        assert result["frameOffsets"] == [0, 3, 6, 7]
        assert result["physicalOffsets"] == [0, 3, 3, 1]
        assert len(list((case_directory / "frames").glob("*.png"))) == 4


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("case_directory", type=Path, nargs="?")
    parser.add_argument("--frame-height", type=int)
    parser.add_argument("--step", type=int)
    parser.add_argument("--scale", type=float)
    parser.add_argument("--output", type=Path)
    parser.add_argument("--self-check", action="store_true")
    args = parser.parse_args()

    if args.self_check:
        self_check()
        print("slice_scroll_truth self-check passed")
        return
    if args.case_directory is None or args.frame_height is None or args.step is None or args.scale is None:
        parser.error("case_directory、--frame-height、--step、--scale 为必填项")

    result = slice_case(args.case_directory, args.frame_height, args.step, args.scale)
    encoded = json.dumps(result, ensure_ascii=False, indent=2)
    if args.output:
        args.output.write_text(encoded + "\n", encoding="utf-8")
    else:
        print(encoded)


if __name__ == "__main__":
    main()
