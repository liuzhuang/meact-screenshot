import hashlib
import json
import shutil
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from io import StringIO
from pathlib import Path
from unittest.mock import patch

from PIL import Image

from feed_card_dataset.dataset_integrity import ensure_dataset_marker
from feed_card_dataset.label_studio_merge import (
    main,
    merge_label_studio_annotations,
)
from feed_card_dataset.yolo_labels import render_review


def write_sample(root: Path, stem: str, label: str) -> None:
    shots = root / "raw" / "shots"
    labels = root / "raw" / "labels"
    review = root / "review"
    for directory in (shots, labels, review):
        directory.mkdir(parents=True, exist_ok=True)

    shot = shots / f"{stem}.png"
    color = tuple(hashlib.sha256(stem.encode()).digest()[:3])
    Image.new("RGB", (100, 50), color).save(shot)
    shot_hash = hashlib.sha256(shot.read_bytes()).hexdigest()
    url = "https://x.com/test/status/1"
    (shots / f"{stem}.json").write_text(
        json.dumps(
            {
                "url": url,
                "hostname": "x.com",
                "outerWidth": 1512,
                "theme": "light",
                "capture": {
                    "shotSha256": shot_hash,
                    "shotSize": [100, 50],
                    "browserZoomPercent": 100,
                },
                "source": {"requestedUrl": url, "finalUrl": url},
            }
        ),
        encoding="utf-8",
    )
    label_path = labels / f"{stem}.txt"
    label_path.write_text(label, encoding="utf-8")
    render_review(shot, label.splitlines(), review / f"{stem}.png")


def annotation_task(
    source: Path,
    filename: str,
    *,
    status: str = "corrected",
    task_id: int = 41,
    annotation_id: int = 91,
) -> dict:
    return {
        "id": task_id,
        "project": 3,
        "data": {
            "filename": filename,
            "image": (
                f"/data/local-files/?d={source.name}/raw/shots/{filename}"
            ),
            "source_shot_sha256": hashlib.sha256(
                (source / "raw" / "shots" / filename).read_bytes()
            ).hexdigest(),
            "source_label_sha256": hashlib.sha256(
                (
                    source
                    / "raw"
                    / "labels"
                    / f"{Path(filename).stem}.txt"
                ).read_bytes()
            ).hexdigest(),
        },
        "annotations": [
            {
                "id": annotation_id,
                "task": task_id,
                "project": 3,
                "completed_by": 7,
                "created_at": "2026-08-01T03:00:00Z",
                "updated_at": "2026-08-01T03:01:00Z",
                "was_cancelled": False,
                "result": [
                    {
                        "from_name": "review_status",
                        "to_name": "image",
                        "type": "choices",
                        "value": {"choices": [status]},
                    },
                    {
                        "from_name": "label",
                        "to_name": "image",
                        "type": "rectanglelabels",
                        "original_width": 100,
                        "original_height": 50,
                        "image_rotation": 0,
                        "value": {
                            "x": 20.0,
                            "y": 10.0,
                            "width": 50.0,
                            "height": 40.0,
                            "rotation": 0,
                            "rectanglelabels": ["content_block"],
                        },
                    },
                ],
            }
        ],
    }


class LabelStudioMergeTest(unittest.TestCase):
    def test_cli_reports_runtime_recovery_error_without_traceback(self):
        stderr = StringIO()
        with (
            patch(
                "sys.argv",
                [
                    "feed-card-label-studio-merge",
                    "--annotations",
                    "annotations.json",
                    "--expected-manifest",
                    "expected.json",
                    "--out",
                    "merge-run",
                ],
            ),
            patch(
                "feed_card_dataset.label_studio_merge.merge_label_studio_annotations",
                side_effect=RuntimeError("数据集恢复失败"),
            ),
            redirect_stderr(stderr),
        ):
            self.assertEqual(main(), 2)

        self.assertEqual(
            json.loads(stderr.getvalue()),
            {"status": "error", "error": "数据集恢复失败"},
        )

    def test_cli_runs_in_dry_run_mode_by_default(self):
        with tempfile.TemporaryDirectory() as directory:
            workspace = Path(directory)
            source = workspace / "feed_dataset_v2"
            output = workspace / "merge-preview"
            stem = "x_chrome_w1512_zoom100_light_00001"
            filename = f"{stem}.png"
            ensure_dataset_marker(source)
            write_sample(
                source,
                stem,
                "0 0.500000 0.500000 0.400000 0.200000\n",
            )
            annotations = workspace / "annotations.json"
            annotations.write_text(
                json.dumps([annotation_task(source, filename)]), encoding="utf-8"
            )
            expected = workspace / "pilot-manifest.json"
            expected.write_text(
                json.dumps({"count": 1, "results": [{"filename": filename}]}),
                encoding="utf-8",
            )

            with (
                patch(
                    "sys.argv",
                    [
                        "feed-card-label-studio-merge",
                        "--source",
                        str(source),
                        "--annotations",
                        str(annotations),
                        "--expected-manifest",
                        str(expected),
                        "--out",
                        str(output),
                    ],
                ),
                redirect_stdout(StringIO()) as stdout,
            ):
                self.assertEqual(main(), 0)

            self.assertEqual(json.loads(stdout.getvalue())["status"], "validated")

    def test_dry_run_validates_export_without_modifying_dataset(self):
        with tempfile.TemporaryDirectory() as directory:
            workspace = Path(directory)
            source = workspace / "feed_dataset_v2"
            output = workspace / "merge-preview"
            stem = "x_chrome_w1512_zoom100_light_00001"
            filename = f"{stem}.png"
            old_label = "0 0.500000 0.500000 0.400000 0.200000\n"
            ensure_dataset_marker(source)
            write_sample(source, stem, old_label)

            annotations = workspace / "annotations.json"
            annotations.write_text(
                json.dumps([annotation_task(source, filename)]), encoding="utf-8"
            )
            expected = workspace / "pilot-manifest.json"
            expected.write_text(
                json.dumps({"count": 1, "results": [{"filename": filename}]}),
                encoding="utf-8",
            )
            label_path = source / "raw" / "labels" / f"{stem}.txt"
            review_path = source / "review" / filename
            old_review_hash = hashlib.sha256(review_path.read_bytes()).hexdigest()

            report = merge_label_studio_annotations(
                source, annotations, expected, output
            )

            self.assertEqual(report["status"], "validated")
            self.assertEqual(report["corrected"], 1)
            self.assertEqual(report["excluded"], 0)
            self.assertEqual(
                label_path.read_text(encoding="utf-8"), old_label
            )
            self.assertEqual(
                hashlib.sha256(review_path.read_bytes()).hexdigest(),
                old_review_hash,
            )
            corrected = json.loads(
                (output / "planned-corrected-manifest.json").read_text(
                    encoding="utf-8"
                )
            )
            self.assertEqual(corrected["results"], [{"filename": filename}])
            self.assertFalse((output / "corrected-manifest.json").exists())
            self.assertFalse((output / "published").exists())
            self.assertTrue((output / "merge-report.json").is_file())

    def test_apply_updates_corrected_and_builds_non_excluded_qc_snapshot(self):
        with tempfile.TemporaryDirectory() as directory:
            workspace = Path(directory)
            source = workspace / "feed_dataset_v2"
            output = workspace / "merge-run"
            qc_review = workspace / "qc-input" / "review"
            corrected_stem = "x_chrome_w1512_zoom100_light_00001"
            excluded_stem = "x_chrome_w1512_zoom100_light_00002"
            old_label = "0 0.500000 0.500000 0.400000 0.200000\n"
            ensure_dataset_marker(source)
            write_sample(source, corrected_stem, old_label)
            write_sample(source, excluded_stem, old_label)

            filenames = [f"{corrected_stem}.png", f"{excluded_stem}.png"]
            annotations = workspace / "annotations.json"
            annotations.write_text(
                json.dumps(
                    [
                        annotation_task(source, filenames[0]),
                        annotation_task(
                            source,
                            filenames[1],
                            status="exclude",
                            task_id=42,
                            annotation_id=92,
                        ),
                    ]
                ),
                encoding="utf-8",
            )
            expected = workspace / "pilot-manifest.json"
            expected.write_text(
                json.dumps(
                    {
                        "count": 2,
                        "results": [{"filename": name} for name in filenames],
                    }
                ),
                encoding="utf-8",
            )
            protected = [
                source / "raw" / "shots" / f"{corrected_stem}.png",
                source / "raw" / "shots" / f"{corrected_stem}.json",
                source / "raw" / "shots" / f"{excluded_stem}.png",
                source / "raw" / "shots" / f"{excluded_stem}.json",
            ]
            protected_hashes = {
                path: hashlib.sha256(path.read_bytes()).hexdigest()
                for path in protected
            }
            old_corrected_review = hashlib.sha256(
                (source / "review" / filenames[0]).read_bytes()
            ).hexdigest()

            report = merge_label_studio_annotations(
                source,
                annotations,
                expected,
                output,
                apply=True,
                qc_review_out=qc_review,
            )

            self.assertEqual(report["status"], "applied")
            self.assertEqual(report["corrected"], 1)
            self.assertEqual(report["excluded"], 1)
            excluded_item = next(
                item for item in report["items"] if item["status"] == "exclude"
            )
            self.assertIsNone(excluded_item["newLabelSha256"])
            self.assertEqual(
                (source / "raw" / "labels" / f"{corrected_stem}.txt").read_text(
                    encoding="utf-8"
                ),
                "0 0.450000 0.300000 0.500000 0.400000\n",
            )
            self.assertEqual(
                (source / "raw" / "labels" / f"{excluded_stem}.txt").read_text(
                    encoding="utf-8"
                ),
                old_label,
            )
            self.assertNotEqual(
                hashlib.sha256(
                    (source / "review" / filenames[0]).read_bytes()
                ).hexdigest(),
                old_corrected_review,
            )
            self.assertEqual(
                {
                    path: hashlib.sha256(path.read_bytes()).hexdigest()
                    for path in protected
                },
                protected_hashes,
            )
            excluded_v2 = json.loads(
                (output / "published" / "excluded-v2-manifest.json").read_text(
                    encoding="utf-8"
                )
            )
            self.assertEqual(
                excluded_v2["results"], [{"filename": filenames[1]}]
            )
            self.assertEqual(
                [path.name for path in qc_review.glob("*.png")],
                [filenames[0]],
            )
            self.assertFalse(next(qc_review.glob("*.png")).is_symlink())
            self.assertFalse((output / "excluded-v2-manifest.json").exists())

    def test_apply_merges_existing_and_current_exclusions(self):
        with tempfile.TemporaryDirectory() as directory:
            workspace = Path(directory)
            source = workspace / "feed_dataset_v2"
            output = workspace / "merge-run"
            qc_review = workspace / "qc-input" / "review"
            stems = [
                "x_chrome_w1512_zoom100_light_00001",
                "x_chrome_w1512_zoom100_light_00002",
                "x_chrome_w1512_zoom100_light_00003",
            ]
            filenames = [f"{stem}.png" for stem in stems]
            label = "0 0.500000 0.500000 0.400000 0.200000\n"
            ensure_dataset_marker(source)
            for stem in stems:
                write_sample(source, stem, label)

            annotations = workspace / "annotations.json"
            annotations.write_text(
                json.dumps(
                    [
                        annotation_task(source, filenames[0]),
                        annotation_task(
                            source,
                            filenames[2],
                            status="exclude",
                            task_id=43,
                            annotation_id=93,
                        ),
                    ]
                ),
                encoding="utf-8",
            )
            expected = workspace / "pilot-manifest.json"
            expected.write_text(
                json.dumps(
                    {
                        "count": 2,
                        "results": [
                            {"filename": filenames[0]},
                            {"filename": filenames[2]},
                        ],
                    }
                ),
                encoding="utf-8",
            )
            existing = workspace / "existing-excluded.json"
            existing.write_text(
                json.dumps(
                    {"count": 1, "results": [{"filename": filenames[1]}]}
                ),
                encoding="utf-8",
            )

            report = merge_label_studio_annotations(
                source,
                annotations,
                expected,
                output,
                apply=True,
                qc_review_out=qc_review,
                existing_exclude_manifest=existing,
            )

            self.assertEqual(
                report["annotationsSha256"],
                hashlib.sha256(annotations.read_bytes()).hexdigest(),
            )
            self.assertEqual(
                report["expectedManifestSha256"],
                hashlib.sha256(expected.read_bytes()).hexdigest(),
            )
            self.assertEqual(
                report["existingExcludeManifestSha256"],
                hashlib.sha256(existing.read_bytes()).hexdigest(),
            )

            excluded_v2 = json.loads(
                (output / "published" / "excluded-v2-manifest.json").read_text(
                    encoding="utf-8"
                )
            )
            self.assertEqual(
                excluded_v2["results"],
                [{"filename": filenames[1]}, {"filename": filenames[2]}],
            )
            self.assertEqual(
                [path.name for path in qc_review.glob("*.png")],
                [filenames[0]],
            )

    def test_apply_removes_published_outputs_when_final_report_write_fails(self):
        with tempfile.TemporaryDirectory() as directory:
            workspace = Path(directory)
            source = workspace / "feed_dataset_v2"
            output = workspace / "merge-run"
            qc_review = workspace / "qc-input" / "review"
            stem = "x_chrome_w1512_zoom100_light_00001"
            filename = f"{stem}.png"
            old_label = "0 0.500000 0.500000 0.400000 0.200000\n"
            ensure_dataset_marker(source)
            write_sample(source, stem, old_label)
            old_review = hashlib.sha256(
                (source / "review" / filename).read_bytes()
            ).hexdigest()
            annotations = workspace / "annotations.json"
            annotations.write_text(
                json.dumps([annotation_task(source, filename)]), encoding="utf-8"
            )
            expected = workspace / "pilot-manifest.json"
            expected.write_text(
                json.dumps({"count": 1, "results": [{"filename": filename}]}),
                encoding="utf-8",
            )
            original_replace = Path.replace
            report_replaces = 0

            def fail_final_report_replace(path, target):
                nonlocal report_replaces
                if Path(target).name == "merge-report.json":
                    report_replaces += 1
                    if report_replaces == 2:
                        raise OSError("simulated final report failure")
                return original_replace(path, target)

            with (
                patch.object(Path, "replace", fail_final_report_replace),
                self.assertRaisesRegex(OSError, "final report failure"),
            ):
                merge_label_studio_annotations(
                    source,
                    annotations,
                    expected,
                    output,
                    apply=True,
                    qc_review_out=qc_review,
                )

            self.assertEqual(
                (source / "raw" / "labels" / f"{stem}.txt").read_text(
                    encoding="utf-8"
                ),
                old_label,
            )
            self.assertEqual(
                hashlib.sha256(
                    (source / "review" / filename).read_bytes()
                ).hexdigest(),
                old_review,
            )
            self.assertFalse(qc_review.exists())
            self.assertFalse((output / "published").exists())
            report = json.loads(
                (output / "merge-report.json").read_text(encoding="utf-8")
            )
            self.assertEqual(report["status"], "rolled_back")

    def test_apply_reports_recovery_failed_when_backup_cannot_be_restored(self):
        with tempfile.TemporaryDirectory() as directory:
            workspace = Path(directory)
            source = workspace / "feed_dataset_v2"
            output = workspace / "merge-run"
            qc_review = workspace / "qc-input" / "review"
            stem = "x_chrome_w1512_zoom100_light_00001"
            filename = f"{stem}.png"
            label = "0 0.500000 0.500000 0.400000 0.200000\n"
            ensure_dataset_marker(source)
            write_sample(source, stem, label)
            annotations = workspace / "annotations.json"
            annotations.write_text(
                json.dumps([annotation_task(source, filename)]), encoding="utf-8"
            )
            expected = workspace / "pilot-manifest.json"
            expected.write_text(
                json.dumps({"count": 1, "results": [{"filename": filename}]}),
                encoding="utf-8",
            )
            original_replace = Path.replace
            report_replaces = 0

            def fail_report_after_removing_backup(path, target):
                nonlocal report_replaces
                if Path(target).name == "merge-report.json":
                    report_replaces += 1
                    if report_replaces == 2:
                        (
                            output
                            / "backups"
                            / "labels"
                            / f"{stem}.txt"
                        ).unlink()
                        raise OSError("simulated final report failure")
                return original_replace(path, target)

            with (
                patch.object(
                    Path,
                    "replace",
                    fail_report_after_removing_backup,
                ),
                self.assertRaisesRegex(RuntimeError, "数据集恢复失败"),
            ):
                merge_label_studio_annotations(
                    source,
                    annotations,
                    expected,
                    output,
                    apply=True,
                    qc_review_out=qc_review,
                )

            report = json.loads(
                (output / "merge-report.json").read_text(encoding="utf-8")
            )
            self.assertEqual(report["status"], "recovery_failed")
            self.assertTrue(report["recoveryErrors"])
            self.assertFalse(qc_review.exists())
            self.assertFalse((output / "published").exists())

    def test_apply_removes_qc_snapshot_when_publish_cleanup_fails(self):
        with tempfile.TemporaryDirectory() as directory:
            workspace = Path(directory)
            source = workspace / "feed_dataset_v2"
            output = workspace / "merge-run"
            qc_review = workspace / "qc-input" / "review"
            stem = "x_chrome_w1512_zoom100_light_00001"
            filename = f"{stem}.png"
            old_label = "0 0.500000 0.500000 0.400000 0.200000\n"
            ensure_dataset_marker(source)
            write_sample(source, stem, old_label)
            annotations = workspace / "annotations.json"
            annotations.write_text(
                json.dumps([annotation_task(source, filename)]), encoding="utf-8"
            )
            expected = workspace / "pilot-manifest.json"
            expected.write_text(
                json.dumps({"count": 1, "results": [{"filename": filename}]}),
                encoding="utf-8",
            )
            original_cleanup = tempfile.TemporaryDirectory.cleanup
            cleanup_calls = 0

            def fail_qc_cleanup(temporary):
                nonlocal cleanup_calls
                cleanup_calls += 1
                if cleanup_calls == 2:
                    original_cleanup(temporary)
                    raise OSError("simulated QC publish cleanup failure")
                return original_cleanup(temporary)

            with (
                patch.object(
                    tempfile.TemporaryDirectory,
                    "cleanup",
                    fail_qc_cleanup,
                ),
                self.assertRaisesRegex(OSError, "QC publish cleanup failure"),
            ):
                merge_label_studio_annotations(
                    source,
                    annotations,
                    expected,
                    output,
                    apply=True,
                    qc_review_out=qc_review,
                )

            self.assertFalse(qc_review.exists())
            self.assertFalse((output / "published").exists())
            self.assertEqual(
                (source / "raw" / "labels" / f"{stem}.txt").read_text(
                    encoding="utf-8"
                ),
                old_label,
            )

    def test_apply_reports_recovery_failed_when_qc_snapshot_cannot_be_removed(self):
        with tempfile.TemporaryDirectory() as directory:
            workspace = Path(directory)
            source = workspace / "feed_dataset_v2"
            output = workspace / "merge-run"
            qc_review = workspace / "qc-input" / "review"
            stem = "x_chrome_w1512_zoom100_light_00001"
            filename = f"{stem}.png"
            label = "0 0.500000 0.500000 0.400000 0.200000\n"
            ensure_dataset_marker(source)
            write_sample(source, stem, label)
            annotations = workspace / "annotations.json"
            annotations.write_text(
                json.dumps([annotation_task(source, filename)]), encoding="utf-8"
            )
            expected = workspace / "pilot-manifest.json"
            expected.write_text(
                json.dumps({"count": 1, "results": [{"filename": filename}]}),
                encoding="utf-8",
            )
            original_cleanup = tempfile.TemporaryDirectory.cleanup
            original_rmtree = shutil.rmtree
            cleanup_calls = 0

            def fail_qc_publish_cleanup(temporary):
                nonlocal cleanup_calls
                cleanup_calls += 1
                if cleanup_calls == 2:
                    original_cleanup(temporary)
                    raise OSError("simulated QC publish cleanup failure")
                return original_cleanup(temporary)

            def refuse_qc_removal(path, *args, **kwargs):
                if Path(path) == qc_review:
                    raise OSError("simulated QC removal failure")
                return original_rmtree(path, *args, **kwargs)

            with (
                patch.object(
                    tempfile.TemporaryDirectory,
                    "cleanup",
                    fail_qc_publish_cleanup,
                ),
                patch.object(shutil, "rmtree", refuse_qc_removal),
                self.assertRaisesRegex(RuntimeError, "QC 输入清理失败"),
            ):
                merge_label_studio_annotations(
                    source,
                    annotations,
                    expected,
                    output,
                    apply=True,
                    qc_review_out=qc_review,
                )

            report = json.loads(
                (output / "merge-report.json").read_text(encoding="utf-8")
            )
            self.assertEqual(report["status"], "recovery_failed")
            self.assertTrue(qc_review.exists())

    def test_apply_does_not_remove_qc_directory_created_by_other_process(self):
        with tempfile.TemporaryDirectory() as directory:
            workspace = Path(directory)
            source = workspace / "feed_dataset_v2"
            output = workspace / "merge-run"
            qc_review = workspace / "qc-input" / "review"
            external_marker = qc_review / "owned-by-other-process.txt"
            stem = "x_chrome_w1512_zoom100_light_00001"
            filename = f"{stem}.png"
            label = "0 0.500000 0.500000 0.400000 0.200000\n"
            ensure_dataset_marker(source)
            write_sample(source, stem, label)
            annotations = workspace / "annotations.json"
            annotations.write_text(
                json.dumps([annotation_task(source, filename)]), encoding="utf-8"
            )
            expected = workspace / "pilot-manifest.json"
            expected.write_text(
                json.dumps({"count": 1, "results": [{"filename": filename}]}),
                encoding="utf-8",
            )
            original_replace = Path.replace
            external_created = False

            def create_external_qc_after_label_replace(path, target):
                nonlocal external_created
                result = original_replace(path, target)
                if (
                    not external_created
                    and Path(target).name == f"{stem}.txt"
                    and Path(target).parent.name == "labels"
                ):
                    external_marker.parent.mkdir(parents=True)
                    external_marker.write_text("keep", encoding="utf-8")
                    external_created = True
                return result

            with (
                patch.object(
                    Path,
                    "replace",
                    create_external_qc_after_label_replace,
                ),
                self.assertRaisesRegex(ValueError, "QC 输入目录已存在"),
            ):
                merge_label_studio_annotations(
                    source,
                    annotations,
                    expected,
                    output,
                    apply=True,
                    qc_review_out=qc_review,
                )

            self.assertEqual(
                external_marker.read_text(encoding="utf-8"), "keep"
            )

    def test_apply_removes_manifests_when_publish_cleanup_fails(self):
        with tempfile.TemporaryDirectory() as directory:
            workspace = Path(directory)
            source = workspace / "feed_dataset_v2"
            output = workspace / "merge-run"
            qc_review = workspace / "qc-input" / "review"
            stem = "x_chrome_w1512_zoom100_light_00001"
            filename = f"{stem}.png"
            old_label = "0 0.500000 0.500000 0.400000 0.200000\n"
            ensure_dataset_marker(source)
            write_sample(source, stem, old_label)
            annotations = workspace / "annotations.json"
            annotations.write_text(
                json.dumps([annotation_task(source, filename)]), encoding="utf-8"
            )
            expected = workspace / "pilot-manifest.json"
            expected.write_text(
                json.dumps({"count": 1, "results": [{"filename": filename}]}),
                encoding="utf-8",
            )
            original_cleanup = tempfile.TemporaryDirectory.cleanup
            cleanup_calls = 0

            def fail_manifest_cleanup(temporary):
                nonlocal cleanup_calls
                cleanup_calls += 1
                if cleanup_calls == 3:
                    original_cleanup(temporary)
                    raise OSError("simulated manifest publish cleanup failure")
                return original_cleanup(temporary)

            with (
                patch.object(
                    tempfile.TemporaryDirectory,
                    "cleanup",
                    fail_manifest_cleanup,
                ),
                self.assertRaisesRegex(
                    OSError, "manifest publish cleanup failure"
                ),
            ):
                merge_label_studio_annotations(
                    source,
                    annotations,
                    expected,
                    output,
                    apply=True,
                    qc_review_out=qc_review,
                )

            self.assertFalse((output / "published").exists())
            self.assertFalse(qc_review.exists())
            self.assertEqual(
                (source / "raw" / "labels" / f"{stem}.txt").read_text(
                    encoding="utf-8"
                ),
                old_label,
            )

    def test_rejects_corrected_sample_still_present_in_existing_exclusions(self):
        with tempfile.TemporaryDirectory() as directory:
            workspace = Path(directory)
            source = workspace / "feed_dataset_v2"
            output = workspace / "merge-run"
            stem = "x_chrome_w1512_zoom100_light_00001"
            filename = f"{stem}.png"
            old_label = "0 0.500000 0.500000 0.400000 0.200000\n"
            ensure_dataset_marker(source)
            write_sample(source, stem, old_label)
            annotations = workspace / "annotations.json"
            annotations.write_text(
                json.dumps([annotation_task(source, filename)]), encoding="utf-8"
            )
            expected = workspace / "pilot-manifest.json"
            expected.write_text(
                json.dumps({"count": 1, "results": [{"filename": filename}]}),
                encoding="utf-8",
            )
            existing = workspace / "existing-excluded.json"
            existing.write_text(
                json.dumps({"count": 1, "results": [{"filename": filename}]}),
                encoding="utf-8",
            )

            with self.assertRaisesRegex(ValueError, "corrected.*现有排除清单"):
                merge_label_studio_annotations(
                    source,
                    annotations,
                    expected,
                    output,
                    apply=True,
                    existing_exclude_manifest=existing,
                )

            self.assertFalse(output.exists())
            self.assertEqual(
                (source / "raw" / "labels" / f"{stem}.txt").read_text(
                    encoding="utf-8"
                ),
                old_label,
            )

    def test_rejects_non_object_annotation_before_writing(self):
        with tempfile.TemporaryDirectory() as directory:
            workspace = Path(directory)
            source = workspace / "feed_dataset_v2"
            output = workspace / "merge-run"
            stem = "x_chrome_w1512_zoom100_light_00001"
            filename = f"{stem}.png"
            old_label = "0 0.500000 0.500000 0.400000 0.200000\n"
            ensure_dataset_marker(source)
            write_sample(source, stem, old_label)

            task = annotation_task(source, filename)
            task["annotations"].append("corrupt")
            annotations = workspace / "annotations.json"
            annotations.write_text(json.dumps([task]), encoding="utf-8")
            expected = workspace / "pilot-manifest.json"
            expected.write_text(
                json.dumps({"count": 1, "results": [{"filename": filename}]}),
                encoding="utf-8",
            )

            with self.assertRaisesRegex(ValueError, "annotation.*对象"):
                merge_label_studio_annotations(
                    source, annotations, expected, output, apply=True
                )

            self.assertFalse(output.exists())
            self.assertEqual(
                (source / "raw" / "labels" / f"{stem}.txt").read_text(
                    encoding="utf-8"
                ),
                old_label,
            )

    def test_rejects_task_when_image_points_to_other_dataset(self):
        with tempfile.TemporaryDirectory() as directory:
            workspace = Path(directory)
            source = workspace / "feed_dataset_v2"
            output = workspace / "merge-run"
            stem = "x_chrome_w1512_zoom100_light_00001"
            label = "0 0.500000 0.500000 0.400000 0.200000\n"
            ensure_dataset_marker(source)
            write_sample(source, stem, label)
            filename = f"{stem}.png"
            task = annotation_task(source, filename)
            task["data"]["image"] = (
                f"/data/local-files/?d=feed_dataset/raw/shots/{filename}"
            )
            annotations = workspace / "annotations.json"
            annotations.write_text(json.dumps([task]), encoding="utf-8")
            expected = workspace / "pilot-manifest.json"
            expected.write_text(
                json.dumps({"count": 1, "results": [{"filename": filename}]}),
                encoding="utf-8",
            )

            with self.assertRaisesRegex(ValueError, "data.image.*不一致"):
                merge_label_studio_annotations(
                    source, annotations, expected, output, apply=True
                )

            self.assertFalse(output.exists())

    def test_rejects_export_created_before_current_label_version(self):
        with tempfile.TemporaryDirectory() as directory:
            workspace = Path(directory)
            source = workspace / "feed_dataset_v2"
            output = workspace / "merge-run"
            stem = "x_chrome_w1512_zoom100_light_00001"
            filename = f"{stem}.png"
            old_label = "0 0.500000 0.500000 0.400000 0.200000\n"
            current_label = "0 0.400000 0.400000 0.200000 0.200000\n"
            ensure_dataset_marker(source)
            write_sample(source, stem, old_label)
            task = annotation_task(source, filename)
            label_path = source / "raw" / "labels" / f"{stem}.txt"
            label_path.write_text(current_label, encoding="utf-8")
            annotations = workspace / "annotations.json"
            annotations.write_text(json.dumps([task]), encoding="utf-8")
            expected = workspace / "pilot-manifest.json"
            expected.write_text(
                json.dumps({"count": 1, "results": [{"filename": filename}]}),
                encoding="utf-8",
            )

            with self.assertRaisesRegex(ValueError, "原标签 SHA.*不一致"):
                merge_label_studio_annotations(
                    source, annotations, expected, output, apply=True
                )

            self.assertFalse(output.exists())
            self.assertEqual(
                label_path.read_text(encoding="utf-8"), current_label
            )

    def test_rejects_export_created_before_current_screenshot_version(self):
        with tempfile.TemporaryDirectory() as directory:
            workspace = Path(directory)
            source = workspace / "feed_dataset_v2"
            output = workspace / "merge-run"
            stem = "x_chrome_w1512_zoom100_light_00001"
            filename = f"{stem}.png"
            label = "0 0.500000 0.500000 0.400000 0.200000\n"
            ensure_dataset_marker(source)
            write_sample(source, stem, label)
            task = annotation_task(source, filename)
            shot_path = source / "raw" / "shots" / filename
            metadata_path = source / "raw" / "shots" / f"{stem}.json"
            Image.new("RGB", (100, 50), "purple").save(shot_path)
            current_shot_sha = hashlib.sha256(shot_path.read_bytes()).hexdigest()
            metadata = json.loads(metadata_path.read_text(encoding="utf-8"))
            metadata["capture"]["shotSha256"] = current_shot_sha
            metadata_path.write_text(json.dumps(metadata), encoding="utf-8")
            annotations = workspace / "annotations.json"
            annotations.write_text(json.dumps([task]), encoding="utf-8")
            expected = workspace / "pilot-manifest.json"
            expected.write_text(
                json.dumps({"count": 1, "results": [{"filename": filename}]}),
                encoding="utf-8",
            )

            with self.assertRaisesRegex(ValueError, "原截图 SHA.*不一致"):
                merge_label_studio_annotations(
                    source, annotations, expected, output, apply=True
                )

            self.assertFalse(output.exists())
            self.assertEqual(
                hashlib.sha256(shot_path.read_bytes()).hexdigest(),
                current_shot_sha,
            )

    def test_rejects_annotation_without_audit_metadata(self):
        with tempfile.TemporaryDirectory() as directory:
            workspace = Path(directory)
            source = workspace / "feed_dataset_v2"
            output = workspace / "merge-run"
            stem = "x_chrome_w1512_zoom100_light_00001"
            filename = f"{stem}.png"
            ensure_dataset_marker(source)
            write_sample(
                source,
                stem,
                "0 0.500000 0.500000 0.400000 0.200000\n",
            )
            task = annotation_task(source, filename)
            del task["annotations"][0]["updated_at"]
            annotations = workspace / "annotations.json"
            annotations.write_text(json.dumps([task]), encoding="utf-8")
            expected = workspace / "pilot-manifest.json"
            expected.write_text(
                json.dumps({"count": 1, "results": [{"filename": filename}]}),
                encoding="utf-8",
            )

            with self.assertRaisesRegex(ValueError, "审计字段"):
                merge_label_studio_annotations(
                    source, annotations, expected, output
                )

            self.assertFalse(output.exists())

    def test_rejects_annotation_bound_to_another_task(self):
        with tempfile.TemporaryDirectory() as directory:
            workspace = Path(directory)
            source = workspace / "feed_dataset_v2"
            output = workspace / "merge-run"
            stem = "x_chrome_w1512_zoom100_light_00001"
            filename = f"{stem}.png"
            ensure_dataset_marker(source)
            write_sample(
                source,
                stem,
                "0 0.500000 0.500000 0.400000 0.200000\n",
            )
            task = annotation_task(source, filename)
            task["annotations"][0]["task"] = 999
            annotations = workspace / "annotations.json"
            annotations.write_text(json.dumps([task]), encoding="utf-8")
            expected = workspace / "expected.json"
            expected.write_text(
                json.dumps({"count": 1, "results": [{"filename": filename}]}),
                encoding="utf-8",
            )

            with self.assertRaisesRegex(ValueError, "task/project"):
                merge_label_studio_annotations(
                    source, annotations, expected, output
                )

            self.assertFalse(output.exists())

    def test_rejects_qc_output_through_symlink_before_writing(self):
        with tempfile.TemporaryDirectory() as directory:
            workspace = Path(directory)
            source = workspace / "feed_dataset_v2"
            output = workspace / "merge-run"
            outside = workspace / "outside"
            outside.mkdir()
            linked_parent = workspace / "linked-qc"
            linked_parent.symlink_to(outside, target_is_directory=True)
            stem = "x_chrome_w1512_zoom100_light_00001"
            filename = f"{stem}.png"
            old_label = "0 0.500000 0.500000 0.400000 0.200000\n"
            ensure_dataset_marker(source)
            write_sample(source, stem, old_label)
            annotations = workspace / "annotations.json"
            annotations.write_text(
                json.dumps([annotation_task(source, filename)]), encoding="utf-8"
            )
            expected = workspace / "pilot-manifest.json"
            expected.write_text(
                json.dumps({"count": 1, "results": [{"filename": filename}]}),
                encoding="utf-8",
            )

            with self.assertRaisesRegex(ValueError, "符号链接"):
                merge_label_studio_annotations(
                    source,
                    annotations,
                    expected,
                    output,
                    apply=True,
                    qc_review_out=linked_parent / "review",
                )

            self.assertFalse(output.exists())
            self.assertEqual(list(outside.iterdir()), [])
            self.assertEqual(
                (source / "raw" / "labels" / f"{stem}.txt").read_text(
                    encoding="utf-8"
                ),
                old_label,
            )

    def test_rejects_output_through_nested_ancestor_symlink(self):
        with tempfile.TemporaryDirectory() as directory:
            workspace = Path(directory)
            source = workspace / "feed_dataset_v2"
            outside = workspace / "outside"
            nested = outside / "existing"
            nested.mkdir(parents=True)
            linked = workspace / "linked"
            linked.symlink_to(outside, target_is_directory=True)
            output = linked / "existing" / "merge-run"
            stem = "x_chrome_w1512_zoom100_light_00001"
            filename = f"{stem}.png"
            old_label = "0 0.500000 0.500000 0.400000 0.200000\n"
            ensure_dataset_marker(source)
            write_sample(source, stem, old_label)
            annotations = workspace / "annotations.json"
            annotations.write_text(
                json.dumps([annotation_task(source, filename)]), encoding="utf-8"
            )
            expected = workspace / "pilot-manifest.json"
            expected.write_text(
                json.dumps({"count": 1, "results": [{"filename": filename}]}),
                encoding="utf-8",
            )

            with self.assertRaisesRegex(ValueError, "符号链接"):
                merge_label_studio_annotations(
                    source, annotations, expected, output, apply=True
                )

            self.assertFalse((nested / "merge-run").exists())
            self.assertEqual(
                (source / "raw" / "labels" / f"{stem}.txt").read_text(
                    encoding="utf-8"
                ),
                old_label,
            )

    def test_rejects_output_nested_under_qc_directory_before_writing(self):
        with tempfile.TemporaryDirectory() as directory:
            workspace = Path(directory)
            source = workspace / "feed_dataset_v2"
            qc_review = workspace / "shared-output"
            output = qc_review / "merge-run"
            stem = "x_chrome_w1512_zoom100_light_00001"
            filename = f"{stem}.png"
            old_label = "0 0.500000 0.500000 0.400000 0.200000\n"
            ensure_dataset_marker(source)
            write_sample(source, stem, old_label)
            annotations = workspace / "annotations.json"
            annotations.write_text(
                json.dumps([annotation_task(source, filename)]), encoding="utf-8"
            )
            expected = workspace / "pilot-manifest.json"
            expected.write_text(
                json.dumps({"count": 1, "results": [{"filename": filename}]}),
                encoding="utf-8",
            )

            with self.assertRaisesRegex(ValueError, "目录不能重叠"):
                merge_label_studio_annotations(
                    source,
                    annotations,
                    expected,
                    output,
                    apply=True,
                    qc_review_out=qc_review,
                )

            self.assertFalse(qc_review.exists())
            self.assertEqual(
                (source / "raw" / "labels" / f"{stem}.txt").read_text(
                    encoding="utf-8"
                ),
                old_label,
            )

    def test_rejects_boolean_task_id(self):
        with tempfile.TemporaryDirectory() as directory:
            workspace = Path(directory)
            source = workspace / "feed_dataset_v2"
            output = workspace / "merge-run"
            stem = "x_chrome_w1512_zoom100_light_00001"
            filename = f"{stem}.png"
            ensure_dataset_marker(source)
            write_sample(
                source,
                stem,
                "0 0.500000 0.500000 0.400000 0.200000\n",
            )
            task = annotation_task(source, filename)
            task["id"] = True
            annotations = workspace / "annotations.json"
            annotations.write_text(json.dumps([task]), encoding="utf-8")
            expected = workspace / "pilot-manifest.json"
            expected.write_text(
                json.dumps({"count": 1, "results": [{"filename": filename}]}),
                encoding="utf-8",
            )

            with self.assertRaisesRegex(ValueError, "task id"):
                merge_label_studio_annotations(
                    source, annotations, expected, output
                )

            self.assertFalse(output.exists())

    def test_rejects_boolean_manifest_count(self):
        with tempfile.TemporaryDirectory() as directory:
            workspace = Path(directory)
            source = workspace / "feed_dataset_v2"
            output = workspace / "merge-run"
            stem = "x_chrome_w1512_zoom100_light_00001"
            filename = f"{stem}.png"
            ensure_dataset_marker(source)
            write_sample(
                source,
                stem,
                "0 0.500000 0.500000 0.400000 0.200000\n",
            )
            annotations = workspace / "annotations.json"
            annotations.write_text(
                json.dumps([annotation_task(source, filename)]), encoding="utf-8"
            )
            expected = workspace / "pilot-manifest.json"
            expected.write_text(
                json.dumps({"count": True, "results": [{"filename": filename}]}),
                encoding="utf-8",
            )

            with self.assertRaisesRegex(ValueError, "count"):
                merge_label_studio_annotations(
                    source, annotations, expected, output
                )

            self.assertFalse(output.exists())


if __name__ == "__main__":
    unittest.main()
