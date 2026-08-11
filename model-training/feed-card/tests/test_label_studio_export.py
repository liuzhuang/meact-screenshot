import hashlib
import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from PIL import Image

from feed_card_dataset.dataset_integrity import ensure_dataset_marker
from feed_card_dataset.label_studio_export import (
    LABEL_CONFIG,
    LabelStudioApiError,
    export_label_studio_tasks,
    import_label_studio_tasks,
    main,
)


def write_sample(
    root: Path,
    stem: str = "x_chrome_w1512_zoom100_light_00001",
) -> None:
    shots = root / "raw" / "shots"
    labels = root / "raw" / "labels"
    review = root / "review"
    for directory in (shots, labels, review):
        directory.mkdir(parents=True, exist_ok=True)

    shot = shots / f"{stem}.png"
    color = tuple(hashlib.sha256(stem.encode()).digest()[:3])
    Image.new("RGB", (100, 50), color).save(shot)
    digest = hashlib.sha256(shot.read_bytes()).hexdigest()
    url = "https://x.com/test/status/1"
    (shots / f"{stem}.json").write_text(
        json.dumps(
            {
                "url": url,
                "hostname": "x.com",
                "outerWidth": 1512,
                "theme": "light",
                "capture": {
                    "shotSha256": digest,
                    "shotSize": [100, 50],
                    "browserZoomPercent": 100,
                },
                "source": {"requestedUrl": url, "finalUrl": url},
            }
        ),
        encoding="utf-8",
    )
    (labels / f"{stem}.txt").write_text(
        "0 0.500000 0.500000 0.400000 0.200000\n",
        encoding="utf-8",
    )
    Image.new("RGB", (50, 25), "white").save(review / f"{stem}.png")


class LabelStudioExportTest(unittest.TestCase):
    def test_cli_passes_shots_directory_to_api_import(self):
        with tempfile.TemporaryDirectory() as directory:
            workspace = Path(directory)
            source = workspace / "feed_dataset"
            output = workspace / "label-studio-tasks.json"
            ensure_dataset_marker(source)
            write_sample(source)

            with (
                patch.dict(
                    "os.environ",
                    {"LABEL_STUDIO_API_KEY": "personal-secret"},
                    clear=True,
                ),
                patch(
                    "sys.argv",
                    [
                        "feed-card-label-studio",
                        "--source",
                        str(source),
                        "--out",
                        str(output),
                        "--expected-count",
                        "1",
                        "--create-project",
                        "Feed Card QA",
                    ],
                ),
                patch(
                    "feed_card_dataset.label_studio_export.import_label_studio_tasks",
                    return_value={"projectId": 7},
                ) as importer,
            ):
                self.assertEqual(main(), 0)

            self.assertEqual(
                importer.call_args.kwargs["local_files_path"],
                source.resolve() / "raw" / "shots",
            )

    def test_cli_checks_api_key_before_exporting_tasks(self):
        with tempfile.TemporaryDirectory() as directory:
            workspace = Path(directory)
            source = workspace / "feed_dataset"
            output = workspace / "label-studio-tasks.json"
            ensure_dataset_marker(source)
            write_sample(source)

            with (
                patch.dict("os.environ", {}, clear=True),
                patch(
                    "sys.argv",
                    [
                        "feed-card-label-studio",
                        "--source",
                        str(source),
                        "--out",
                        str(output),
                        "--expected-count",
                        "1",
                        "--create-project",
                        "Feed Card QA",
                    ],
                ),
            ):
                self.assertEqual(main(), 2)

            self.assertFalse(output.exists())

    def test_exports_validated_yolo_labels_as_predictions(self):
        with tempfile.TemporaryDirectory() as directory:
            workspace = Path(directory)
            source = workspace / "feed_dataset"
            output = workspace / "label-studio-tasks.json"
            ensure_dataset_marker(source)
            write_sample(source)

            report = export_label_studio_tasks(
                source, output, expected_count=1
            )

            self.assertEqual(report["tasks"], 1)
            self.assertEqual(report["boxes"], 1)
            self.assertEqual(
                report["localFilesDocumentRoot"], str(workspace.resolve())
            )
            self.assertEqual(
                report["localFilesStoragePath"],
                str(source.resolve() / "raw" / "shots"),
            )
            task = json.loads(output.read_text(encoding="utf-8"))[0]
            self.assertEqual(
                task["data"]["image"],
                "/data/local-files/?d=feed_dataset/raw/shots/"
                "x_chrome_w1512_zoom100_light_00001.png",
            )
            stem = "x_chrome_w1512_zoom100_light_00001"
            self.assertEqual(
                task["data"]["source_shot_sha256"],
                hashlib.sha256(
                    (source / "raw" / "shots" / f"{stem}.png").read_bytes()
                ).hexdigest(),
            )
            self.assertEqual(
                task["data"]["source_label_sha256"],
                hashlib.sha256(
                    (source / "raw" / "labels" / f"{stem}.txt").read_bytes()
                ).hexdigest(),
            )
            prediction = task["predictions"][0]
            self.assertEqual(prediction["model_version"], "dom-v1")
            result = prediction["result"][0]
            self.assertEqual(
                (result["original_width"], result["original_height"]),
                (100, 50),
            )
            self.assertEqual(
                result["value"],
                {
                    "x": 30.0,
                    "y": 40.0,
                    "width": 40.0,
                    "height": 20.0,
                    "rotation": 0,
                    "rectanglelabels": ["content_block"],
                },
            )

    def test_rejects_boolean_expected_count(self):
        with tempfile.TemporaryDirectory() as directory:
            workspace = Path(directory)
            source = workspace / "feed_dataset"
            ensure_dataset_marker(source)
            write_sample(source)

            with self.assertRaisesRegex(ValueError, "expected-count"):
                export_label_studio_tasks(
                    source,
                    workspace / "tasks.json",
                    expected_count=True,
                )

    def test_merges_qc_fields_and_can_export_only_suspects(self):
        with tempfile.TemporaryDirectory() as directory:
            workspace = Path(directory)
            source = workspace / "feed_dataset"
            ensure_dataset_marker(source)
            suspect_stem = "x_chrome_w1512_zoom100_light_00001"
            ok_stem = "x_chrome_w1512_zoom100_light_00002"
            write_sample(source, suspect_stem)
            write_sample(source, ok_stem)
            manifest = workspace / "suspect.json"
            manifest.write_text(
                json.dumps(
                    {
                        "count": 1,
                        "results": [
                            {
                                "filename": f"{suspect_stem}.png",
                                "verdict": "suspect",
                                "missing": 1,
                                "extra": [],
                                "bad_edges": [],
                                "note": "顶部漏框",
                            }
                        ],
                    }
                ),
                encoding="utf-8",
            )

            all_output = workspace / "all.json"
            all_report = export_label_studio_tasks(
                source,
                all_output,
                expected_count=2,
                qc_manifest=manifest,
            )
            all_tasks = json.loads(all_output.read_text(encoding="utf-8"))
            data_by_name = {
                task["data"]["filename"]: task["data"] for task in all_tasks
            }
            self.assertEqual(all_report["tasks"], 2)
            self.assertEqual(all_report["qcSuspects"], 1)
            self.assertEqual(
                data_by_name[f"{suspect_stem}.png"]["qc_verdict"],
                "suspect",
            )
            self.assertEqual(
                data_by_name[f"{suspect_stem}.png"]["qc_note"],
                "顶部漏框",
            )
            self.assertEqual(
                data_by_name[f"{ok_stem}.png"]["qc_verdict"],
                "not_listed",
            )

            suspect_output = workspace / "suspect-only.json"
            suspect_report = export_label_studio_tasks(
                source,
                suspect_output,
                expected_count=2,
                qc_manifest=manifest,
                only_suspect=True,
            )
            suspect_tasks = json.loads(
                suspect_output.read_text(encoding="utf-8")
            )
            self.assertEqual(suspect_report["datasetSamples"], 2)
            self.assertEqual(suspect_report["tasks"], 1)
            self.assertEqual(
                suspect_tasks[0]["data"]["filename"],
                f"{suspect_stem}.png",
            )

    def test_rejects_qc_manifest_file_outside_dataset(self):
        with tempfile.TemporaryDirectory() as directory:
            workspace = Path(directory)
            source = workspace / "feed_dataset"
            ensure_dataset_marker(source)
            write_sample(source)
            manifest = workspace / "suspect.json"
            manifest.write_text(
                json.dumps(
                    {
                        "count": 1,
                        "results": [
                            {
                                "filename": "unknown.png",
                                "verdict": "suspect",
                                "missing": 1,
                                "extra": [],
                                "bad_edges": [],
                                "note": "漏框",
                            }
                        ],
                    }
                ),
                encoding="utf-8",
            )

            with self.assertRaisesRegex(ValueError, "数据集外文件"):
                export_label_studio_tasks(
                    source,
                    workspace / "tasks.json",
                    qc_manifest=manifest,
                )

    def test_rejects_boolean_qc_manifest_count(self):
        with tempfile.TemporaryDirectory() as directory:
            workspace = Path(directory)
            source = workspace / "feed_dataset"
            ensure_dataset_marker(source)
            stem = "x_chrome_w1512_zoom100_light_00001"
            filename = f"{stem}.png"
            write_sample(source, stem)
            manifest = workspace / "suspect.json"
            manifest.write_text(
                json.dumps(
                    {
                        "count": True,
                        "results": [
                            {
                                "filename": filename,
                                "verdict": "suspect",
                                "missing": 1,
                                "extra": [],
                                "bad_edges": [],
                                "note": "漏框",
                            }
                        ],
                    }
                ),
                encoding="utf-8",
            )

            with self.assertRaisesRegex(ValueError, "count"):
                export_label_studio_tasks(
                    source,
                    workspace / "tasks.json",
                    qc_manifest=manifest,
                )

    def test_creates_project_and_imports_with_personal_token(self):
        calls = []
        local_files_path = Path("/datasets/feed/raw/shots")

        def requester(api_url, path, **kwargs):
            calls.append((api_url, path, kwargs))
            if path == "/api/token/refresh":
                return {"access": "short-lived-access"}
            if path == "/api/projects":
                return {
                    "id": 7,
                    "title": "Feed Card QA",
                }
            if path == "/api/projects/7":
                return {
                    "id": 7,
                    "title": "Feed Card QA",
                    "task_number": 0,
                    "label_config": LABEL_CONFIG,
                }
            if path == "/api/storages/localfiles/?project=7":
                return []
            if path == "/api/storages/localfiles/":
                return {
                    "id": 11,
                    "project": 7,
                    "path": str(local_files_path),
                    "title": "Feed Card Images",
                }
            if path == "/api/projects/7/import":
                return {"task_count": 1, "predictions_count": 1}
            self.fail(f"unexpected request: {path}")

        tasks = [{"data": {"image": "image.png"}, "predictions": [{}]}]
        report = import_label_studio_tasks(
            tasks,
            "http://localhost:8081/",
            "personal-secret",
            local_files_path=local_files_path,
            project_title="Feed Card QA",
            requester=requester,
        )

        self.assertEqual(report["projectId"], 7)
        self.assertTrue(report["projectCreated"])
        self.assertEqual(report["importedTasks"], 1)
        self.assertEqual(calls[0][1], "/api/token/refresh")
        self.assertNotIn("authorization", calls[0][2])
        self.assertEqual(
            calls[1][2]["authorization"], "Bearer short-lived-access"
        )
        self.assertEqual(
            calls[1][2]["payload"]["label_config"], LABEL_CONFIG
        )
        self.assertEqual(calls[2][1], "/api/projects/7")
        self.assertEqual(
            calls[2][2]["authorization"], "Bearer short-lived-access"
        )
        self.assertEqual(
            calls[4][2]["payload"],
            {
                "project": 7,
                "title": "Feed Card Images",
                "path": str(local_files_path),
                "use_blob_urls": True,
            },
        )
        self.assertEqual(
            report["localFilesStorage"],
            {
                "id": 11,
                "path": str(local_files_path),
                "created": True,
            },
        )
        self.assertNotIn("personal-secret", json.dumps(report))

    def test_refuses_boolean_created_project_id_before_followup_request(self):
        calls = []

        def requester(api_url, path, **kwargs):
            calls.append(path)
            if path == "/api/projects":
                return {"id": True, "title": "Created"}
            self.fail(f"unexpected request: {path}")

        with self.assertRaisesRegex(
            LabelStudioApiError, "新建项目响应缺少有效 id"
        ):
            import_label_studio_tasks(
                [{"data": {"image": "image.png"}, "predictions": [{}]}],
                "http://localhost:8081",
                "legacy-secret",
                local_files_path=Path("/datasets/feed/raw/shots"),
                project_title="Feed Card QA",
                token_type="legacy",
                requester=requester,
            )

        self.assertEqual(calls, ["/api/projects"])

    def test_imports_into_empty_existing_project_with_legacy_token(self):
        calls = []
        local_files_path = Path("/datasets/feed/raw/shots")

        def requester(api_url, path, **kwargs):
            calls.append((path, kwargs))
            if path == "/api/projects/3":
                return {
                    "id": 3,
                    "title": "Existing",
                    "task_number": 0,
                    "label_config": LABEL_CONFIG,
                }
            if path == "/api/storages/localfiles/?project=3":
                return [
                    {
                        "id": 9,
                        "project": 3,
                        "path": f"{local_files_path}/",
                    }
                ]
            if path == "/api/projects/3/import":
                return {"task_count": 1, "predictions_count": 1}
            self.fail(f"unexpected request: {path}")

        report = import_label_studio_tasks(
            [{"data": {"image": "image.png"}, "predictions": [{}]}],
            "http://localhost:8081",
            "legacy-secret",
            local_files_path=local_files_path,
            project_id=3,
            token_type="legacy",
            requester=requester,
        )

        self.assertFalse(report["projectCreated"])
        self.assertEqual([path for path, _ in calls], [
            "/api/projects/3",
            "/api/storages/localfiles/?project=3",
            "/api/projects/3/import",
        ])
        self.assertEqual(
            report["localFilesStorage"],
            {
                "id": 9,
                "path": str(local_files_path),
                "created": False,
            },
        )
        self.assertTrue(
            all(
                kwargs["authorization"] == "Token legacy-secret"
                for _, kwargs in calls
            )
        )

    def test_refuses_boolean_local_storage_id_from_api(self):
        local_files_path = Path("/datasets/feed/raw/shots")

        def requester(api_url, path, **kwargs):
            if path == "/api/projects/3":
                return {
                    "id": 3,
                    "title": "Existing",
                    "task_number": 0,
                    "label_config": LABEL_CONFIG,
                }
            if path == "/api/storages/localfiles/?project=3":
                return [{"id": True, "path": str(local_files_path)}]
            self.fail(f"unexpected request: {path}")

        with self.assertRaisesRegex(
            LabelStudioApiError, "存储缺少有效 id"
        ):
            import_label_studio_tasks(
                [{"data": {"image": "image.png"}, "predictions": [{}]}],
                "http://localhost:8081",
                "legacy-secret",
                local_files_path=local_files_path,
                project_id=3,
                token_type="legacy",
                requester=requester,
            )

    def test_refuses_boolean_import_counts_from_api(self):
        local_files_path = Path("/datasets/feed/raw/shots")

        def requester(api_url, path, **kwargs):
            if path == "/api/projects/3":
                return {
                    "id": 3,
                    "title": "Existing",
                    "task_number": 0,
                    "label_config": LABEL_CONFIG,
                }
            if path == "/api/storages/localfiles/?project=3":
                return [{"id": 9, "path": str(local_files_path)}]
            if path == "/api/projects/3/import":
                return {"task_count": True, "predictions_count": True}
            self.fail(f"unexpected request: {path}")

        with self.assertRaisesRegex(
            LabelStudioApiError, "返回任务数"
        ):
            import_label_studio_tasks(
                [{"data": {"image": "image.png"}, "predictions": [{}]}],
                "http://localhost:8081",
                "legacy-secret",
                local_files_path=local_files_path,
                project_id=3,
                token_type="legacy",
                requester=requester,
            )

    def test_refuses_existing_project_with_tasks(self):
        def requester(api_url, path, **kwargs):
            return {
                "id": 3,
                "title": "Existing",
                "task_number": 1,
                "label_config": LABEL_CONFIG,
            }

        with self.assertRaisesRegex(ValueError, "已有 1 个任务"):
            import_label_studio_tasks(
                [{"data": {"image": "image.png"}, "predictions": [{}]}],
                "http://localhost:8081",
                "legacy-secret",
                local_files_path=Path("/datasets/feed/raw/shots"),
                project_id=3,
                token_type="legacy",
                requester=requester,
            )

    def test_refuses_boolean_project_id_from_api(self):
        def requester(api_url, path, **kwargs):
            return {
                "id": True,
                "title": "Existing",
                "task_number": 0,
                "label_config": LABEL_CONFIG,
            }

        with self.assertRaisesRegex(
            LabelStudioApiError, "项目缺少有效 id"
        ):
            import_label_studio_tasks(
                [{"data": {"image": "image.png"}, "predictions": [{}]}],
                "http://localhost:8081",
                "legacy-secret",
                local_files_path=Path("/datasets/feed/raw/shots"),
                project_id=3,
                token_type="legacy",
                requester=requester,
            )

    def test_refuses_boolean_project_id_argument_before_api_call(self):
        def requester(api_url, path, **kwargs):
            self.fail(f"unexpected request: {path}")

        with self.assertRaisesRegex(ValueError, "project-id"):
            import_label_studio_tasks(
                [{"data": {"image": "image.png"}, "predictions": [{}]}],
                "http://localhost:8081",
                "legacy-secret",
                local_files_path=Path("/datasets/feed/raw/shots"),
                project_id=True,
                token_type="legacy",
                requester=requester,
            )

    def test_refuses_boolean_api_timeout_before_api_call(self):
        def requester(api_url, path, **kwargs):
            self.fail(f"unexpected request: {path}")

        with self.assertRaisesRegex(ValueError, "api-timeout"):
            import_label_studio_tasks(
                [{"data": {"image": "image.png"}, "predictions": [{}]}],
                "http://localhost:8081",
                "legacy-secret",
                local_files_path=Path("/datasets/feed/raw/shots"),
                project_id=3,
                token_type="legacy",
                timeout=True,
                requester=requester,
            )

    def test_refuses_boolean_project_task_count_from_api(self):
        def requester(api_url, path, **kwargs):
            return {
                "id": 3,
                "title": "Existing",
                "task_number": False,
                "label_config": LABEL_CONFIG,
            }

        with self.assertRaisesRegex(
            LabelStudioApiError, "缺少有效任务数"
        ):
            import_label_studio_tasks(
                [{"data": {"image": "image.png"}, "predictions": [{}]}],
                "http://localhost:8081",
                "legacy-secret",
                local_files_path=Path("/datasets/feed/raw/shots"),
                project_id=3,
                token_type="legacy",
                requester=requester,
            )

    def test_refuses_project_without_required_review_status(self):
        rectangle_only = """<View>
  <Image name="image" value="$image"/>
  <RectangleLabels name="label" toName="image">
    <Label value="content_block"/>
  </RectangleLabels>
</View>"""

        def requester(api_url, path, **kwargs):
            return {
                "id": 3,
                "title": "Existing",
                "task_number": 0,
                "label_config": rectangle_only,
            }

        with self.assertRaisesRegex(ValueError, "review_status"):
            import_label_studio_tasks(
                [{"data": {"image": "image.png"}, "predictions": [{}]}],
                "http://localhost:8081",
                "legacy-secret",
                local_files_path=Path("/datasets/feed/raw/shots"),
                project_id=3,
                token_type="legacy",
                requester=requester,
            )

    def test_refuses_project_when_content_block_belongs_to_other_controller(self):
        mismatched = """<View>
  <Image name="image" value="$image"/>
  <RectangleLabels name="label" toName="image">
    <Label value="other"/>
  </RectangleLabels>
  <RectangleLabels name="other_label" toName="image">
    <Label value="content_block"/>
  </RectangleLabels>
  <Choices name="review_status" toName="image" choice="single-radio" required="true">
    <Choice value="corrected"/>
    <Choice value="exclude"/>
  </Choices>
</View>"""

        def requester(api_url, path, **kwargs):
            return {
                "id": 3,
                "title": "Existing",
                "task_number": 0,
                "label_config": mismatched,
            }

        with self.assertRaisesRegex(ValueError, "content_block"):
            import_label_studio_tasks(
                [{"data": {"image": "image.png"}, "predictions": [{}]}],
                "http://localhost:8081",
                "legacy-secret",
                local_files_path=Path("/datasets/feed/raw/shots"),
                project_id=3,
                token_type="legacy",
                requester=requester,
            )


if __name__ == "__main__":
    unittest.main()
