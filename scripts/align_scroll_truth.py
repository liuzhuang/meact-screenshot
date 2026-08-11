#!/usr/bin/env python3
"""Independently locate captured scroll frames inside a browser full-page truth image."""

from __future__ import annotations

import argparse
import json
from pathlib import Path

import numpy as np
from PIL import Image


ANALYSIS_WIDTH = 128
COARSE_VERTICAL_SCALE = 0.25
BAND_START_RATIO = 0.30
BAND_END_RATIO = 0.75
HORIZONTAL_INSET_RATIO = 0.08
REFINE_RADIUS = 24


def grayscale_at_width(image: Image.Image, height: int | None = None) -> np.ndarray:
    target_height = height or image.height
    return np.asarray(
        image.convert("L").resize((ANALYSIS_WIDTH, target_height), Image.Resampling.BILINEAR),
        dtype=np.int16,
    )


def best_vertical_match(search: np.ndarray, template: np.ndarray) -> tuple[int, float, float]:
    if template.shape[0] > search.shape[0] or template.shape[1] != search.shape[1]:
        raise ValueError("template does not fit search image")

    scores = np.empty(search.shape[0] - template.shape[0] + 1, dtype=np.float64)
    for y in range(scores.size):
        scores[y] = np.mean(np.abs(search[y : y + template.shape[0]] - template))

    best = int(np.argmin(scores))
    excluded_start = max(0, best - 2)
    excluded_end = min(scores.size, best + 3)
    alternatives = np.concatenate((scores[:excluded_start], scores[excluded_end:]))
    second = float(np.min(alternatives)) if alternatives.size else float(scores[best])
    return best, float(scores[best]), second - float(scores[best])


def locate_frame(
    truth: Image.Image,
    frame: Image.Image,
    expected_top: float | None = None,
) -> dict[str, float]:
    if truth.width != frame.width:
        raise ValueError(f"truth/frame width mismatch: {truth.width} != {frame.width}")

    left = round(ANALYSIS_WIDTH * HORIZONTAL_INSET_RATIO)
    right = ANALYSIS_WIDTH - left
    band_start = round(frame.height * BAND_START_RATIO)
    band_end = round(frame.height * BAND_END_RATIO)

    full_truth = grayscale_at_width(truth)[:, left:right]
    full_frame_band = grayscale_at_width(frame)[band_start:band_end, left:right]
    if expected_top is None:
        coarse_truth_height = max(1, round(truth.height * COARSE_VERTICAL_SCALE))
        coarse_frame_height = max(1, round(frame.height * COARSE_VERTICAL_SCALE))
        coarse_truth = grayscale_at_width(truth, coarse_truth_height)[:, left:right]
        coarse_frame = grayscale_at_width(frame, coarse_frame_height)[:, left:right]
        coarse_band_start = round(coarse_frame_height * BAND_START_RATIO)
        coarse_band_end = round(coarse_frame_height * BAND_END_RATIO)
        coarse_y, _, _ = best_vertical_match(
            coarse_truth,
            coarse_frame[coarse_band_start:coarse_band_end],
        )
        coarse_top = round(coarse_y / COARSE_VERTICAL_SCALE) - band_start
        search_radius = REFINE_RADIUS
    else:
        coarse_top = round(expected_top)
        search_radius = max(REFINE_RADIUS * 4, round(frame.height * 0.25))

    search_start = max(0, coarse_top + band_start - search_radius)
    search_end = min(
        truth.height,
        coarse_top + band_start + full_frame_band.shape[0] + search_radius + 1,
    )
    refined_y, score, score_gap = best_vertical_match(
        full_truth[search_start:search_end],
        full_frame_band,
    )
    top = float(search_start + refined_y - band_start)
    if expected_top is not None and score_gap <= 0.25:
        top = float(expected_top)
    return {
        "top": top,
        "score": score,
        "scoreGap": score_gap,
    }


def run(case_directory: Path) -> dict[str, object]:
    truth_path = case_directory / "truth.png"
    frame_paths = sorted((case_directory / "frames").glob("*.png"))
    if not truth_path.is_file():
        raise ValueError(f"missing truth image: {truth_path}")
    if len(frame_paths) < 2:
        raise ValueError(f"at least two frames are required: {case_directory / 'frames'}")

    with Image.open(truth_path) as truth_source:
        truth = truth_source.copy()
    physical_offsets = None
    absolute_offsets = None
    manifest_path = case_directory / "manifest.json"
    if manifest_path.is_file():
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        values = [entry.get("physicalOffset") for entry in manifest]
        if len(values) == len(frame_paths) and values[0] == 0 and all(value is not None for value in values):
            physical_offsets = values
        values = [entry.get("offset") for entry in manifest]
        if len(values) == len(frame_paths) and values[0] == 0 and all(value is not None for value in values):
            absolute_offsets = values

    matches = []
    for index, frame_path in enumerate(frame_paths):
        with Image.open(frame_path) as frame_source:
            frame = frame_source.copy()
        expected_top = absolute_offsets[index] if absolute_offsets is not None else None
        if expected_top is None and index > 0 and physical_offsets is not None:
            expected_top = matches[-1]["top"] + physical_offsets[index]
        match = locate_frame(truth, frame, expected_top=expected_top)
        match["filename"] = frame_path.name
        matches.append(match)

    origin = matches[0]["top"]
    offsets = [round(match["top"] - origin, 3) for match in matches]
    if offsets[0] != 0 or any(current <= previous for previous, current in zip(offsets, offsets[1:])):
        raise ValueError(f"frame positions are not strictly increasing: {offsets}")

    return {
        "truthSize": {"width": truth.width, "height": truth.height},
        "frameOffsets": offsets,
        "seamOffsets": [round(current - previous, 3) for previous, current in zip(offsets, offsets[1:])],
        "matches": matches,
    }


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("case_directory", type=Path)
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()

    result = run(args.case_directory)
    encoded = json.dumps(result, ensure_ascii=False, indent=2)
    if args.output:
        args.output.write_text(encoded + "\n", encoding="utf-8")
    else:
        print(encoded)


if __name__ == "__main__":
    main()
