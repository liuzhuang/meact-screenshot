#!/usr/bin/env python3
"""
Validate collected samples and build the fixed-size YOLO training dataset.
"""

import argparse
import json
import math
import random
import re
import sys
import tempfile
from dataclasses import dataclass
from pathlib import Path
from urllib.parse import urlparse, urlunparse

from PIL import Image

from .collector import SITE_NAMES
from .dataset_integrity import (
    artifact_paths,
    environment_matches,
    validate_dataset_marker,
    validate_label,
    validate_sample,
)
from .dataset_lock import (
    LockUnavailableError,
    acquire_dataset_lock,
    release_locks,
)
from .letterbox import CANVAS_H, CANVAS_W, LetterboxMeta, letterbox
from .yolo_labels import render_review


SAMPLE_NAME = re.compile(
    r"^(?P<site>[a-z][a-z0-9-]*)_[a-z][a-z0-9-]*_w(?P<width>\d+)_"
    r"zoom(?P<zoom>\d+)_(?P<theme>light|dark)_(?P<index>\d+)$"
)


@dataclass(frozen=True)
class Sample:
    stem: str
    paths: tuple[Path, ...]
    site: str
    width: int
    zoom: int
    theme: str
    source_key: str


def convert_labels(label_path: Path, meta: LetterboxMeta) -> str:
    """
    Transform original-image normalized YOLO labels to canvas-normalized labels.
    """

    labels = validate_label(label_path)
    converted = []
    for line in labels.splitlines():
        class_id, x_center, y_center, width, height = line.split()
        x_center = float(x_center) * meta.src_w * meta.scale + meta.pad_x
        y_center = float(y_center) * meta.src_h * meta.scale + meta.pad_y
        width = float(width) * meta.src_w * meta.scale
        height = float(height) * meta.src_h * meta.scale
        converted.append(
            f"{class_id} {x_center / CANVAS_W:.6f} "
            f"{y_center / CANVAS_H:.6f} {width / CANVAS_W:.6f} "
            f"{height / CANVAS_H:.6f}"
        )
    return "\n".join(converted) + "\n"


def _load_samples(root: Path) -> list[Sample]:
    validate_dataset_marker(root)
    shots = root / "raw" / "shots"
    if shots.is_symlink() or not shots.is_dir():
        raise ValueError(f"截图目录不存在或不安全: {shots}")
    samples = []
    hashes = {}
    for shot_path in sorted(shots.glob("*.png")):
        match = SAMPLE_NAME.fullmatch(shot_path.stem)
        if match is None:
            raise ValueError(f"样本文件名不符合约定: {shot_path.name}")
        paths = artifact_paths(root, shot_path.stem)
        if any(path.is_symlink() for path in paths):
            raise ValueError(f"样本不能包含符号链接: {shot_path.stem}")
        if not all(path.is_file() for path in paths):
            raise ValueError(f"样本四件套不完整: {shot_path.stem}")
        shot_hash, _ = validate_sample(paths)
        if shot_hash in hashes:
            raise ValueError(
                f"截图重复: {shot_path.stem} 与 {hashes[shot_hash]}，"
                "请先运行 feed-card-audit"
            )
        hashes[shot_hash] = shot_path.stem
        meta = json.loads(paths[1].read_text(encoding="utf-8"))
        if not environment_matches(
            meta,
            width=int(match["width"]),
            zoom=int(match["zoom"]),
            theme=match["theme"],
        ):
            raise ValueError(f"{shot_path.stem}: 文件名与采集环境元数据不一致")
        hostname = str(meta["hostname"]).lower()
        if SITE_NAMES.get(hostname) != match["site"]:
            raise ValueError(f"{shot_path.stem}: 文件名与站点元数据不一致")
        source = meta["source"]
        requested_url = source["requestedUrl"]
        if source["finalUrl"] != meta["url"]:
            raise ValueError(f"{shot_path.stem}: 来源 URL 元数据不一致")
        parsed = urlparse(requested_url)
        if (
            parsed.scheme != "https"
            or SITE_NAMES.get(parsed.hostname or "") != match["site"]
        ):
            raise ValueError(f"{shot_path.stem}: requestedUrl 无效")
        samples.append(
            Sample(
                shot_path.stem,
                paths,
                match["site"],
                int(match["width"]),
                int(match["zoom"]),
                match["theme"],
                urlunparse(
                    (
                        "https",
                        match["site"],
                        parsed.path.rstrip("/") or "/",
                        parsed.params,
                        parsed.query,
                        "",
                    )
                ),
            )
        )
    if not samples:
        raise ValueError(f"没有可预处理的有效样本: {shots}")
    return samples


def _load_excluded_stems(manifest: Path) -> set[str]:
    if manifest.is_symlink() or not manifest.is_file():
        raise ValueError(f"排除清单不存在或不安全: {manifest}")
    payload = json.loads(manifest.read_text(encoding="utf-8"))
    if not isinstance(payload, dict) or not isinstance(payload.get("results"), list):
        raise ValueError("排除清单必须包含 results 数组")
    stems = set()
    for index, result in enumerate(payload["results"], 1):
        filename = result.get("filename") if isinstance(result, dict) else None
        if (
            not isinstance(filename, str)
            or Path(filename).name != filename
            or Path(filename).suffix != ".png"
            or SAMPLE_NAME.fullmatch(Path(filename).stem) is None
        ):
            raise ValueError(f"排除清单 results[{index}].filename 无效")
        stem = Path(filename).stem
        if stem in stems:
            raise ValueError(f"排除清单包含重复样本: {filename}")
        stems.add(stem)
    return stems


def _split_samples(
    samples: list[Sample], val_ratio: float, seed: int
) -> tuple[dict[str, str], dict[str, dict[str, int]]]:
    if not 0 < val_ratio < 1:
        raise ValueError("val_ratio 必须在 0 和 1 之间")
    strata = {}
    for sample in samples:
        strata.setdefault((sample.site, sample.width), []).append(sample)
    for (site, width), group in sorted(strata.items()):
        if len({sample.source_key for sample in group}) < 2:
            raise ValueError(f"分层 {site}@{width} 至少需要 2 个不同来源 URL")

    assignments = {}
    sources_by_site = {}
    for sample in samples:
        sources_by_site.setdefault(sample.site, set()).add(sample.source_key)
    for site, source_keys in sorted(sources_by_site.items()):
        ordered = sorted(source_keys)
        val_count = max(1, min(len(ordered) - 1, round(len(ordered) * val_ratio)))
        rng = random.Random(f"{seed}:{site}")
        candidates = set()
        for _ in range(max(64, min(1024, len(ordered) * 32))):
            shuffled = ordered.copy()
            rng.shuffle(shuffled)
            candidates.add(frozenset(shuffled[:val_count]))
        valid = []
        site_strata = [
            group for (stratum_site, _), group in strata.items()
            if stratum_site == site
        ]
        for val_sources in candidates:
            counts = [
                sum(sample.source_key in val_sources for sample in group)
                for group in site_strata
            ]
            if all(0 < count < len(group) for count, group in zip(counts, site_strata)):
                score = sum(
                    abs(count / len(group) - val_ratio)
                    for count, group in zip(counts, site_strata)
                )
                valid.append((score, tuple(sorted(val_sources)), val_sources))
        if not valid:
            raise ValueError(
                f"{site}: 无法按来源 URL 划分并保持每个宽度都有 train/val"
            )
        val_sources = min(valid)[2]
        for sample in samples:
            if sample.site == site:
                assignments[sample.stem] = (
                    "val" if sample.source_key in val_sources else "train"
                )

    summary = {}
    for (site, width), group in sorted(strata.items()):
        val_count = sum(assignments[sample.stem] == "val" for sample in group)
        summary[f"{site}@{width}"] = {
            "train": len(group) - val_count,
            "val": val_count,
        }
    return assignments, summary


def _write_data_yaml(path: Path, dataset_root: Path, val: str) -> None:
    path.write_text(
        f"path: {json.dumps(str(dataset_root), ensure_ascii=False)}\n"
        "train: images/train\n"
        f"val: {val}\n"
        "names:\n"
        "  0: content_block\n"
        "validationProvenance: dom_holdout\n",
        encoding="utf-8",
    )


def _percentile(values: list[float], percentile: float) -> float:
    ordered = sorted(values)
    position = (len(ordered) - 1) * percentile / 100
    lower = int(position)
    upper = min(lower + 1, len(ordered) - 1)
    fraction = position - lower
    return ordered[lower] * (1 - fraction) + ordered[upper] * fraction


def _required_scale(p1: float, p99: float) -> float:
    return math.sqrt(p99 / p1) - 1


def _write_group_files(
    stage: Path,
    destination: Path,
    samples: list[Sample],
    assignments: dict[str, str],
) -> dict[str, int]:
    dimensions = {}
    for sample in samples:
        if assignments[sample.stem] != "val":
            continue
        values = (
            (sample.site, f"data_{sample.site}.yaml"),
            (f"w{sample.width}", f"data_w{sample.width}.yaml"),
            (f"zoom{sample.zoom}", f"data_zoom{sample.zoom}.yaml"),
            (sample.theme, f"data_{sample.theme}.yaml"),
        )
        for key, yaml_name in values:
            dimensions.setdefault((key, yaml_name), []).append(sample)

    splits = stage / "splits"
    splits.mkdir()
    counts = {}
    for (key, yaml_name), group in sorted(dimensions.items()):
        list_name = f"val_{Path(yaml_name).stem.removeprefix('data_')}.txt"
        list_path = splits / list_name
        list_path.write_text(
            "\n".join(
                str((destination / "images" / "val" / f"{sample.stem}.png"))
                for sample in sorted(group, key=lambda sample: sample.stem)
            )
            + "\n",
            encoding="utf-8",
        )
        _write_data_yaml(
            stage / yaml_name,
            destination,
            f"splits/{list_name}",
        )
        counts[key] = len(group)
    return counts


def prepare_dataset(
    source: Path,
    destination: Path,
    *,
    val_ratio: float = 0.2,
    seed: int = 1,
    review_count: int = 10,
    exclude_manifest: Path | None = None,
) -> dict:
    """
    Build an immutable training snapshot while holding the collected dataset lock.
    """

    if source.is_symlink() or not source.is_dir():
        raise ValueError(f"数据集目录不存在或不安全: {source}")
    if destination.is_symlink():
        raise ValueError(f"训练输出目录不能是符号链接: {destination}")
    source = source.resolve()
    destination = destination.resolve()
    if destination == source or destination.is_relative_to(source):
        raise ValueError("训练产物不能写入受管数据集目录")
    if destination.exists():
        raise ValueError(f"训练输出目录已存在: {destination}")
    if review_count < 0:
        raise ValueError("review_count 不能小于 0")
    if exclude_manifest is not None:
        if exclude_manifest.is_symlink() or not exclude_manifest.is_file():
            raise ValueError(f"排除清单不存在或不安全: {exclude_manifest}")
        exclude_manifest = exclude_manifest.resolve()

    destination.parent.mkdir(parents=True, exist_ok=True)
    lock_handles = acquire_dataset_lock(source)
    try:
        source_samples = _load_samples(source)
        excluded_stems = (
            _load_excluded_stems(exclude_manifest)
            if exclude_manifest is not None
            else set()
        )
        unknown = excluded_stems - {sample.stem for sample in source_samples}
        if unknown:
            raise ValueError(f"排除清单包含数据集外样本: {min(unknown)}.png")
        samples = [
            sample for sample in source_samples if sample.stem not in excluded_stems
        ]
        if not samples:
            raise ValueError("排除后没有可预处理的有效样本")
        assignments, strata = _split_samples(samples, val_ratio, seed)
        with tempfile.TemporaryDirectory(
            prefix=f".{destination.name}-", dir=destination.parent
        ) as temporary:
            stage = Path(temporary) / destination.name
            for split in ("train", "val"):
                (stage / "images" / split).mkdir(parents=True)
                (stage / "labels" / split).mkdir(parents=True)

            widths = []
            for sample in samples:
                split = assignments[sample.stem]
                shot_path, _, label_path, _ = sample.paths
                with Image.open(shot_path) as image:
                    canvas, meta = letterbox(image)
                image_output = stage / "images" / split / shot_path.name
                label_output = stage / "labels" / split / label_path.name
                canvas.save(image_output)
                converted = convert_labels(label_path, meta)
                label_output.write_text(converted, encoding="utf-8")
                validate_label(label_output)
                widths.extend(
                    float(line.split()[3]) * CANVAS_W
                    for line in converted.splitlines()
                )

            _write_data_yaml(stage / "data.yaml", destination, "images/val")
            group_counts = _write_group_files(
                stage, destination, samples, assignments
            )
            selected = random.Random(seed).sample(
                sorted(samples, key=lambda sample: sample.stem),
                min(review_count, len(samples)),
            )
            for sample in selected:
                split = assignments[sample.stem]
                image_path = stage / "images" / split / f"{sample.stem}.png"
                label_path = stage / "labels" / split / f"{sample.stem}.txt"
                render_review(
                    image_path,
                    label_path.read_text(encoding="utf-8").splitlines(),
                    stage / "review" / f"{sample.stem}.png",
                )

            p1 = _percentile(widths, 1)
            p50 = _percentile(widths, 50)
            p99 = _percentile(widths, 99)
            required_scale = _required_scale(p1, p99)
            report = {
                "status": "prepared",
                "source": str(source),
                "destination": str(destination),
                "sourceSamples": len(source_samples),
                "excludedSamples": len(excluded_stems),
                "excludeManifest": (
                    str(exclude_manifest) if exclude_manifest is not None else None
                ),
                "samples": {
                    split: sum(value == split for value in assignments.values())
                    for split in ("train", "val")
                },
                "strata": strata,
                "validationGroups": group_counts,
                "validationProvenance": "dom_holdout",
                "reviewSamples": len(selected),
                "cardWidths": {
                    "count": len(widths),
                    "p1": round(p1, 3),
                    "p50": round(p50, 3),
                    "p99": round(p99, 3),
                    "requiredScale": round(required_scale, 4),
                },
            }
            (stage / "prepare-report.json").write_text(
                json.dumps(report, ensure_ascii=False, indent=2) + "\n",
                encoding="utf-8",
            )
            stage.replace(destination)
        return report
    finally:
        release_locks(lock_handles)


def main() -> int:
    parser = argparse.ArgumentParser(
        description="校验采集样本并生成 1344×800 YOLO 训练数据集"
    )
    parser.add_argument("--source", type=Path, default=Path("feed_dataset"))
    parser.add_argument("--out", type=Path, default=Path("feed_train"))
    parser.add_argument("--val-ratio", type=float, default=0.2)
    parser.add_argument("--seed", type=int, default=1)
    parser.add_argument("--review-count", type=int, default=10)
    parser.add_argument("--exclude-manifest", type=Path)
    args = parser.parse_args()
    try:
        report = prepare_dataset(
            args.source,
            args.out,
            val_ratio=args.val_ratio,
            seed=args.seed,
            review_count=args.review_count,
            exclude_manifest=args.exclude_manifest,
        )
    except (
        json.JSONDecodeError,
        KeyError,
        LockUnavailableError,
        OSError,
        TypeError,
        ValueError,
    ) as error:
        print(
            json.dumps(
                {"status": "error", "error": str(error)}, ensure_ascii=False
            ),
            file=sys.stderr,
        )
        return 2
    print(json.dumps(report, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
