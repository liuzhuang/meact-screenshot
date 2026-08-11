#!/usr/bin/env python3
"""Validate and merge submitted Label Studio annotations into a dataset."""

import argparse
import hashlib
import json
import math
import os
import shutil
import sys
import tempfile
from pathlib import Path
from urllib.parse import quote

from PIL import Image

from .dataset_auditor import scan_dataset
from .dataset_integrity import validate_label, validate_png
from .dataset_lock import (
    LockUnavailableError,
    acquire_dataset_lock,
    release_locks,
    validate_dataset_paths,
)
from .prepare_dataset import SAMPLE_NAME, _load_samples
from .yolo_labels import render_review


def _sha256_bytes(content: bytes) -> str:
    return hashlib.sha256(content).hexdigest()


def _sha256_file(path: Path) -> str:
    return _sha256_bytes(path.read_bytes())


def _atomic_bytes(path: Path, content: bytes) -> None:
    temporary = path.parent / f".{path.name}.{os.getpid()}.tmp"
    try:
        temporary.write_bytes(content)
        temporary.replace(path)
    finally:
        temporary.unlink(missing_ok=True)


def _atomic_json(path: Path, payload: object) -> None:
    _atomic_bytes(
        path,
        (json.dumps(payload, ensure_ascii=False, indent=2) + "\n").encode(
            "utf-8"
        ),
    )


def _validate_new_directory_path(path: Path, label: str) -> Path:
    absolute = Path(os.path.abspath(path))
    if absolute.exists():
        raise ValueError(f"{label}已存在: {absolute}")
    root = Path(absolute.anchor)
    component = absolute
    while component != root:
        if component.is_symlink() and component.parent != root:
            raise ValueError(f"{label}路径不能包含符号链接: {component}")
        if component.exists() and not component.is_dir():
            raise ValueError(f"{label}父路径必须是普通目录: {component}")
        component = component.parent
    return absolute


def _load_json_file(path: Path, label: str) -> tuple[object, bytes]:
    if path.is_symlink() or not path.is_file():
        raise ValueError(f"{label}不存在或不安全: {path}")
    content = path.read_bytes()
    return json.loads(content), content


def _load_manifest_filenames(
    path: Path, label: str, *, allow_empty: bool = False
) -> tuple[list[str], bytes]:
    payload, content = _load_json_file(path, label)
    if not isinstance(payload, dict) or not isinstance(payload.get("results"), list):
        raise ValueError(f"{label}必须包含 results 数组")
    results = payload["results"]
    if "count" in payload:
        count = payload["count"]
        if (
            isinstance(count, bool)
            or not isinstance(count, int)
            or count != len(results)
        ):
            raise ValueError(f"{label} count 与 results 数量不一致")
    filenames = []
    for index, item in enumerate(results, 1):
        filename = item.get("filename") if isinstance(item, dict) else None
        if (
            not isinstance(filename, str)
            or Path(filename).name != filename
            or Path(filename).suffix != ".png"
            or SAMPLE_NAME.fullmatch(Path(filename).stem) is None
        ):
            raise ValueError(f"{label} results[{index}].filename 无效")
        if filename in filenames:
            raise ValueError(f"{label}包含重复样本: {filename}")
        filenames.append(filename)
    if not filenames and not allow_empty:
        raise ValueError(f"{label}不能为空")
    return filenames, content


def _load_expected_filenames(path: Path) -> tuple[list[str], bytes]:
    return _load_manifest_filenames(path, "期望清单")


def _number(value: object, field: str) -> float:
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        raise ValueError(f"{field} 必须是数字")
    number = float(value)
    if not math.isfinite(number):
        raise ValueError(f"{field} 必须是有限数")
    return number


def _is_positive_int(value: object) -> bool:
    return not isinstance(value, bool) and isinstance(value, int) and value > 0


def _sha256_field(data: dict, field: str, filename: str) -> str:
    value = data.get(field)
    if (
        not isinstance(value, str)
        or len(value) != 64
        or any(character not in "0123456789abcdef" for character in value)
    ):
        raise ValueError(f"{filename}: {field} 无效")
    return value


def _rectangle_line(result: dict, width: int, height: int, filename: str) -> str:
    if (
        result.get("from_name") != "label"
        or result.get("to_name") != "image"
        or result.get("type") != "rectanglelabels"
    ):
        raise ValueError(f"{filename}: 标注结果类型无效")
    if result.get("original_width") != width or result.get("original_height") != height:
        raise ValueError(f"{filename}: 标注原图尺寸不一致")
    if _number(result.get("image_rotation", 0), "image_rotation") != 0:
        raise ValueError(f"{filename}: 不支持旋转后的图片")
    value = result.get("value")
    if not isinstance(value, dict):
        raise ValueError(f"{filename}: 矩形 value 无效")
    if value.get("rectanglelabels") != ["content_block"]:
        raise ValueError(f"{filename}: 只支持 content_block 类别")
    if _number(value.get("rotation", 0), "rotation") != 0:
        raise ValueError(f"{filename}: 不支持旋转矩形")
    x = _number(value.get("x"), "x")
    y = _number(value.get("y"), "y")
    box_width = _number(value.get("width"), "width")
    box_height = _number(value.get("height"), "height")
    if (
        x < 0
        or y < 0
        or box_width <= 0
        or box_height <= 0
        or x + box_width > 100
        or y + box_height > 100
    ):
        raise ValueError(f"{filename}: 矩形坐标超出图片")
    return (
        f"0 {(x + box_width / 2) / 100:.6f} "
        f"{(y + box_height / 2) / 100:.6f} "
        f"{box_width / 100:.6f} {box_height / 100:.6f}"
    )


def _parse_task(
    task: object,
    sample_by_filename: dict[str, object],
    local_files_document_root: Path,
) -> dict:
    if not isinstance(task, dict):
        raise ValueError("Label Studio 导出包含非对象任务")
    data = task.get("data")
    filename = data.get("filename") if isinstance(data, dict) else None
    if not isinstance(filename, str) or Path(filename).name != filename:
        raise ValueError("Label Studio 任务缺少有效 data.filename")
    sample = sample_by_filename.get(filename)
    if sample is None:
        raise ValueError(f"Label Studio 导出包含数据集外样本: {filename}")
    image_reference = quote(
        sample.paths[0].relative_to(local_files_document_root).as_posix(),
        safe="/",
    )
    if data.get("image") != f"/data/local-files/?d={image_reference}":
        raise ValueError(f"{filename}: data.image 与 data.filename 不一致")
    source_shot_sha256 = _sha256_field(
        data, "source_shot_sha256", filename
    )
    source_label_sha256 = _sha256_field(
        data, "source_label_sha256", filename
    )
    annotations = task.get("annotations")
    if not isinstance(annotations, list):
        raise ValueError(f"{filename}: annotations 必须是数组")
    if any(not isinstance(annotation, dict) for annotation in annotations):
        raise ValueError(f"{filename}: annotation 必须是对象")
    if any(
        "was_cancelled" in annotation
        and not isinstance(annotation["was_cancelled"], bool)
        for annotation in annotations
    ):
        raise ValueError(f"{filename}: annotation was_cancelled 无效")
    submitted = [
        annotation
        for annotation in annotations
        if not annotation.get("was_cancelled", False)
    ]
    if len(submitted) != 1:
        raise ValueError(f"{filename}: 必须且只能有一份未取消 annotation")
    annotation = submitted[0]
    results = annotation.get("result")
    if not isinstance(results, list):
        raise ValueError(f"{filename}: annotation result 必须是数组")

    status_results = [
        result
        for result in results
        if isinstance(result, dict)
        and result.get("from_name") == "review_status"
        and result.get("to_name") == "image"
        and result.get("type") == "choices"
    ]
    if len(status_results) != 1:
        raise ValueError(f"{filename}: 必须且只能提交一个 review_status")
    status_value = status_results[0].get("value")
    choices = status_value.get("choices") if isinstance(status_value, dict) else None
    if choices not in (["corrected"], ["exclude"]):
        raise ValueError(f"{filename}: review_status 无效")
    status = choices[0]

    rectangle_results = []
    for result in results:
        if result in status_results:
            continue
        if not isinstance(result, dict) or result.get("from_name") != "label":
            raise ValueError(f"{filename}: 包含不支持的标注结果")
        rectangle_results.append(result)
    if status == "corrected" and not rectangle_results:
        raise ValueError(f"{filename}: corrected 至少需要一个 content_block 框")

    shot_path, _, label_path, _ = sample.paths
    if source_shot_sha256 != _sha256_file(shot_path):
        raise ValueError(f"{filename}: 原截图 SHA 与当前数据集不一致")
    if source_label_sha256 != _sha256_file(label_path):
        raise ValueError(f"{filename}: 原标签 SHA 与当前数据集不一致")
    with Image.open(shot_path) as image:
        width, height = image.size
    lines = [
        _rectangle_line(result, width, height, filename)
        for result in rectangle_results
    ]
    old_content = label_path.read_bytes()
    new_content = (
        ("\n".join(lines) + "\n").encode("utf-8")
        if status == "corrected"
        else b""
    )
    annotation_id = annotation.get("id")
    if not _is_positive_int(annotation_id):
        raise ValueError(f"{filename}: annotation id 无效")
    task_id = task.get("id")
    if not _is_positive_int(task_id):
        raise ValueError(f"{filename}: task id 无效")
    project_id = task.get("project")
    if not _is_positive_int(project_id):
        raise ValueError(f"{filename}: project id 无效")
    if (
        annotation.get("task") != task_id
        or annotation.get("project") != project_id
    ):
        raise ValueError(f"{filename}: annotation 与 task/project 不一致")
    completed_by = annotation.get("completed_by")
    annotator = (
        completed_by.get("id")
        if isinstance(completed_by, dict)
        else completed_by
    )
    created_at = annotation.get("created_at")
    updated_at = annotation.get("updated_at")
    if (
        not _is_positive_int(annotator)
        or not isinstance(created_at, str)
        or not created_at.strip()
        or not isinstance(updated_at, str)
        or not updated_at.strip()
    ):
        raise ValueError(f"{filename}: annotation 审计字段无效")
    return {
        "filename": filename,
        "status": status,
        "taskId": task_id,
        "projectId": project_id,
        "annotationId": annotation_id,
        "annotator": annotator,
        "createdAt": created_at,
        "updatedAt": updated_at,
        "sourceShotSha256": source_shot_sha256,
        "oldLabelSha256": _sha256_bytes(old_content),
        "newLabelSha256": _sha256_bytes(new_content) if new_content else None,
        "lines": lines,
    }


def _write_run_directory(
    output: Path,
    report: dict,
    items: list[dict],
    cumulative_excluded: set[str],
) -> None:
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(
        prefix=f".{output.name}-", dir=output.parent
    ) as temporary:
        stage = Path(temporary) / output.name
        stage.mkdir()
        if report["mode"] == "dry-run":
            _write_manifests(
                stage, items, cumulative_excluded, prefix="planned-"
            )
        _atomic_json(stage / "merge-report.json", report)
        stage.replace(output)


def _write_manifests(
    directory: Path,
    items: list[dict],
    cumulative_excluded: set[str],
    *,
    prefix: str = "",
) -> None:
    directory.mkdir(parents=True, exist_ok=True)
    corrected = [
        {"filename": item["filename"]}
        for item in items
        if item["status"] == "corrected"
    ]
    excluded = [
        {"filename": item["filename"]}
        for item in items
        if item["status"] == "exclude"
    ]
    excluded_v2 = [
        {"filename": filename} for filename in sorted(cumulative_excluded)
    ]
    for name, payload in (
        ("corrected-manifest.json", {"count": len(corrected), "results": corrected}),
        ("excluded-manifest.json", {"count": len(excluded), "results": excluded}),
        ("excluded-v2-manifest.json", {"count": len(excluded_v2), "results": excluded_v2}),
    ):
        _atomic_json(directory / f"{prefix}{name}", payload)


def _publish_manifests(
    output: Path,
    items: list[dict],
    cumulative_excluded: set[str],
    owned_paths: set[Path],
) -> Path:
    destination = output / "published"
    published = False
    try:
        with tempfile.TemporaryDirectory(
            prefix=".published-", dir=output
        ) as temporary:
            stage = Path(temporary) / "published"
            _write_manifests(stage, items, cumulative_excluded)
            stage.replace(destination)
            owned_paths.add(destination)
            published = True
    except BaseException:
        if published:
            shutil.rmtree(destination)
            owned_paths.discard(destination)
        raise
    return destination


def _backup_corrected(output: Path, source: Path, items: list[dict]) -> None:
    labels = output / "backups" / "labels"
    reviews = output / "backups" / "review"
    labels.mkdir(parents=True)
    reviews.mkdir(parents=True)
    for item in items:
        if item["status"] != "corrected":
            continue
        stem = Path(item["filename"]).stem
        shutil.copyfile(
            source / "raw" / "labels" / f"{stem}.txt",
            labels / f"{stem}.txt",
        )
        shutil.copyfile(
            source / "review" / item["filename"],
            reviews / item["filename"],
        )


def _stage_corrected(source: Path, items: list[dict]) -> list[tuple[Path, ...]]:
    staged = []
    try:
        for item in items:
            if item["status"] != "corrected":
                continue
            stem = Path(item["filename"]).stem
            shot = source / "raw" / "shots" / item["filename"]
            label = source / "raw" / "labels" / f"{stem}.txt"
            review = source / "review" / item["filename"]
            label_stage = label.parent / f".{label.name}.{os.getpid()}.merge.tmp"
            review_stage = review.parent / f".{review.name}.{os.getpid()}.merge.tmp.png"
            label_stage.write_text(
                "\n".join(item["lines"]) + "\n", encoding="utf-8"
            )
            validate_label(label_stage)
            render_review(shot, item["lines"], review_stage)
            validate_png(review_stage)
            staged.append((label_stage, label, review_stage, review))
        return staged
    except BaseException:
        if "label_stage" in locals():
            label_stage.unlink(missing_ok=True)
        if "review_stage" in locals():
            review_stage.unlink(missing_ok=True)
        for paths in staged:
            paths[0].unlink(missing_ok=True)
            paths[2].unlink(missing_ok=True)
        raise


def _rollback_corrected(output: Path, source: Path, items: list[dict]) -> None:
    for item in items:
        if item["status"] != "corrected":
            continue
        stem = Path(item["filename"]).stem
        _atomic_bytes(
            source / "raw" / "labels" / f"{stem}.txt",
            (output / "backups" / "labels" / f"{stem}.txt").read_bytes(),
        )
        _atomic_bytes(
            source / "review" / item["filename"],
            (output / "backups" / "review" / item["filename"]).read_bytes(),
        )


def _publish_qc_review(
    source: Path,
    samples: list[object],
    excluded_filenames: set[str],
    destination: Path,
    owned_paths: set[Path],
) -> dict:
    destination = _validate_new_directory_path(destination, "QC 输入目录")
    if destination == source or destination.is_relative_to(source):
        raise ValueError("QC 输入目录不能位于受管数据集内")
    destination.parent.mkdir(parents=True, exist_ok=True)
    copied = []
    published = False
    try:
        with tempfile.TemporaryDirectory(
            prefix=f".{destination.name}-", dir=destination.parent
        ) as temporary:
            stage = Path(temporary) / destination.name
            stage.mkdir()
            for sample in samples:
                filename = sample.paths[0].name
                if filename in excluded_filenames:
                    continue
                source_review = sample.paths[3]
                copied_review = stage / filename
                shutil.copyfile(source_review, copied_review)
                if _sha256_file(copied_review) != _sha256_file(source_review):
                    raise OSError(f"QC 审核图复制校验失败: {filename}")
                copied.append(filename)
            if not copied:
                raise ValueError("排除后没有可质检的审核图")
            stage.replace(destination)
            owned_paths.add(destination)
            published = True
    except BaseException:
        if published:
            shutil.rmtree(destination)
            owned_paths.discard(destination)
        raise
    return {
        "reviewDir": str(destination),
        "expectedCount": len(copied),
        "excluded": len(excluded_filenames),
    }


def merge_label_studio_annotations(
    source: Path,
    annotations: Path,
    expected_manifest: Path,
    output: Path,
    *,
    apply: bool = False,
    qc_review_out: Path | None = None,
    existing_exclude_manifest: Path | None = None,
) -> dict:
    """Validate one export batch and optionally apply it to a managed dataset."""

    source = Path(source)
    annotations = Path(annotations)
    expected_manifest = Path(expected_manifest)
    output = Path(output)
    validate_dataset_paths(source)
    if source.is_symlink() or not source.is_dir():
        raise ValueError(f"数据集目录不存在或不安全: {source}")
    source = source.resolve()
    output = _validate_new_directory_path(output, "回写产物目录")
    resolved_output = output.resolve(strict=False)
    if resolved_output == source or resolved_output.is_relative_to(source):
        raise ValueError("回写产物目录不能位于受管数据集内")
    if qc_review_out is not None:
        qc_review_out = _validate_new_directory_path(
            Path(qc_review_out), "QC 输入目录"
        )
        resolved_qc_review_out = qc_review_out.resolve(strict=False)
        if (
            resolved_qc_review_out == source
            or resolved_qc_review_out.is_relative_to(source)
        ):
            raise ValueError("QC 输入目录不能位于受管数据集内")
        if (
            resolved_qc_review_out == resolved_output
            or resolved_qc_review_out.is_relative_to(resolved_output)
            or resolved_output.is_relative_to(resolved_qc_review_out)
        ):
            raise ValueError("QC 输入目录与回写产物目录不能重叠")

    expected_filenames, expected_manifest_content = _load_expected_filenames(
        expected_manifest
    )
    if existing_exclude_manifest is not None:
        existing_excluded_list, existing_exclude_manifest_content = (
            _load_manifest_filenames(
                Path(existing_exclude_manifest),
                "现有排除清单",
                allow_empty=True,
            )
        )
        existing_excluded = set(existing_excluded_list)
    else:
        existing_excluded = set()
        existing_exclude_manifest_content = None
    exported, annotations_content = _load_json_file(
        annotations, "Label Studio 导出"
    )
    if not isinstance(exported, list):
        raise ValueError("Label Studio 导出顶层必须是任务数组")

    lock_handles = acquire_dataset_lock(source)
    try:
        samples = _load_samples(source)
        sample_by_filename = {sample.paths[0].name: sample for sample in samples}
        unknown_expected = set(expected_filenames) - set(sample_by_filename)
        if unknown_expected:
            raise ValueError(
                f"期望清单包含数据集外样本: {min(unknown_expected)}"
            )
        unknown_excluded = existing_excluded - set(sample_by_filename)
        if unknown_excluded:
            raise ValueError(
                f"现有排除清单包含数据集外样本: {min(unknown_excluded)}"
            )
        items = [
            _parse_task(task, sample_by_filename, source.parent)
            for task in exported
        ]
        actual_filenames = [item["filename"] for item in items]
        if len(actual_filenames) != len(set(actual_filenames)):
            raise ValueError("Label Studio 导出包含重复任务")
        if set(actual_filenames) != set(expected_filenames):
            missing = sorted(set(expected_filenames) - set(actual_filenames))
            extra = sorted(set(actual_filenames) - set(expected_filenames))
            raise ValueError(
                "Label Studio 任务与期望清单不一致: "
                f"missing={missing[:5]} extra={extra[:5]}"
            )
        corrected_existing = existing_excluded & {
            item["filename"]
            for item in items
            if item["status"] == "corrected"
        }
        if corrected_existing:
            raise ValueError(
                "corrected 样本仍在现有排除清单中: "
                f"{min(corrected_existing)}"
            )
        items.sort(key=lambda item: expected_filenames.index(item["filename"]))
        report_items = [
            {key: value for key, value in item.items() if key != "lines"}
            for item in items
        ]
        cumulative_excluded = existing_excluded | {
            item["filename"]
            for item in items
            if item["status"] == "exclude"
        }
        report = {
            "status": "ready" if apply else "validated",
            "mode": "apply" if apply else "dry-run",
            "source": str(source),
            "annotations": str(annotations.resolve()),
            "annotationsSha256": _sha256_bytes(annotations_content),
            "expectedManifest": str(expected_manifest.resolve()),
            "expectedManifestSha256": _sha256_bytes(
                expected_manifest_content
            ),
            "datasetSamples": len(samples),
            "expectedTasks": len(expected_filenames),
            "corrected": sum(item["status"] == "corrected" for item in items),
            "excluded": sum(item["status"] == "exclude" for item in items),
            "existingExcludeManifest": (
                str(Path(existing_exclude_manifest).resolve())
                if existing_exclude_manifest is not None
                else None
            ),
            "existingExcludeManifestSha256": (
                _sha256_bytes(existing_exclude_manifest_content)
                if existing_exclude_manifest_content is not None
                else None
            ),
            "cumulativeExcluded": len(cumulative_excluded),
            "items": report_items,
        }
        _write_run_directory(output, report, items, cumulative_excluded)
        if apply:
            staged = []
            mutation_started = False
            owned_paths: set[Path] = set()
            try:
                _backup_corrected(output, source, items)
                staged = _stage_corrected(source, items)
                for label_stage, label, review_stage, review in staged:
                    mutation_started = True
                    label_stage.replace(label)
                    review_stage.replace(review)
                findings, complete_samples = scan_dataset(source)
                if findings:
                    raise ValueError(
                        f"回写后数据集审计发现 {len(findings)} 个问题"
                    )
                report["datasetAudit"] = {
                    "status": "clean",
                    "completeSamples": complete_samples,
                }
                if qc_review_out is not None:
                    report["qcInput"] = _publish_qc_review(
                        source,
                        samples,
                        cumulative_excluded,
                        qc_review_out,
                        owned_paths,
                    )
                published_manifests = _publish_manifests(
                    output, items, cumulative_excluded, owned_paths
                )
                report["publishedManifests"] = str(published_manifests)
                report["status"] = "applied"
                _atomic_json(output / "merge-report.json", report)
            except BaseException as error:
                recovery_errors = []
                if mutation_started:
                    try:
                        _rollback_corrected(output, source, items)
                    except Exception as recovery_error:
                        recovery_errors.append(f"数据集恢复失败: {recovery_error}")
                for path, description in (
                    (output / "published", "清单"),
                    (qc_review_out, "QC 输入"),
                ):
                    if path is None or path not in owned_paths:
                        continue
                    try:
                        if path.is_symlink() or not path.is_dir():
                            raise OSError(f"残留路径不是普通目录: {path}")
                        shutil.rmtree(path)
                    except Exception as recovery_error:
                        recovery_errors.append(
                            f"{description}清理失败: {recovery_error}"
                        )
                report["status"] = (
                    "recovery_failed"
                    if recovery_errors
                    else "rolled_back"
                    if mutation_started
                    else "failed"
                )
                report["error"] = str(error)
                report.pop("qcInput", None)
                report.pop("publishedManifests", None)
                if recovery_errors:
                    report["recoveryErrors"] = recovery_errors
                _atomic_json(output / "merge-report.json", report)
                if recovery_errors:
                    raise RuntimeError("；".join(recovery_errors)) from error
                raise
            finally:
                for label_stage, _, review_stage, _ in staged:
                    label_stage.unlink(missing_ok=True)
                    review_stage.unlink(missing_ok=True)
        return report
    finally:
        release_locks(lock_handles)


def main() -> int:
    parser = argparse.ArgumentParser(
        description="校验并回写 Label Studio 人工标注"
    )
    parser.add_argument("--source", type=Path, default=Path("feed_dataset_v2"))
    parser.add_argument("--annotations", type=Path, required=True)
    parser.add_argument("--expected-manifest", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--apply", action="store_true")
    parser.add_argument("--qc-review-out", type=Path)
    parser.add_argument("--existing-exclude-manifest", type=Path)
    args = parser.parse_args()
    try:
        if args.qc_review_out is not None and not args.apply:
            raise ValueError("qc-review-out 必须与 --apply 同时使用")
        report = merge_label_studio_annotations(
            args.source,
            args.annotations,
            args.expected_manifest,
            args.out,
            apply=args.apply,
            qc_review_out=args.qc_review_out,
            existing_exclude_manifest=args.existing_exclude_manifest,
        )
    except (
        FileExistsError,
        json.JSONDecodeError,
        KeyError,
        LockUnavailableError,
        OSError,
        RuntimeError,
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
