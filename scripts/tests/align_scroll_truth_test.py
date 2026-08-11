#!/usr/bin/env python3

import json
import subprocess
import tempfile
from pathlib import Path

import numpy as np
from PIL import Image


ROOT = Path(__file__).resolve().parents[2]
ALIGNER = ROOT / "scripts" / "align_scroll_truth.py"


def run(case: Path) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ["python3", str(ALIGNER), str(case)],
        check=False,
        capture_output=True,
        text=True,
    )


with tempfile.TemporaryDirectory() as directory:
    case = Path(directory)
    frames = case / "frames"
    frames.mkdir()

    pixels = np.random.default_rng(7).integers(0, 256, (1000, 320, 3), dtype=np.uint8)
    Image.fromarray(pixels).save(case / "truth.png")
    offsets = [0, 180, 360, 540, 760]
    for index, offset in enumerate(offsets):
        Image.fromarray(pixels[offset : offset + 240]).save(frames / f"frame-{index:03}.png")

    result = run(case)
    assert result.returncode == 0, result.stderr
    assert json.loads(result.stdout)["frameOffsets"] == [float(value) for value in offsets]

    Image.open(frames / "frame-000.png").save(frames / "frame-001.png")
    duplicate = run(case)
    assert duplicate.returncode != 0
    assert "not strictly increasing" in duplicate.stderr

with tempfile.TemporaryDirectory() as directory:
    case = Path(directory)
    frames = case / "frames"
    frames.mkdir()

    stripe = np.tile(np.arange(320, dtype=np.uint8), (1200, 1))
    pixels = np.stack((stripe, stripe, stripe), axis=2)
    Image.fromarray(pixels).save(case / "truth.png")
    offsets = [0, 200, 400, 600, 800]
    manifest = []
    for index, offset in enumerate(offsets):
        Image.fromarray(pixels[offset : offset + 300]).save(frames / f"frame-{index:03}.png")
        manifest.append({"physicalOffset": 0 if index == 0 else 200})
    (case / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")

    repeated = run(case)
    assert repeated.returncode == 0, repeated.stderr
    assert json.loads(repeated.stdout)["frameOffsets"] == [float(value) for value in offsets]

print("align_scroll_truth: ok")
