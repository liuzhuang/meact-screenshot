import hashlib
import json
import sys
import tempfile
import types
import unittest
from pathlib import Path
from unittest.mock import patch

from PIL import Image

from feed_card_dataset.dataset_integrity import ensure_dataset_marker
from feed_card_dataset.dataset_lock import (
    LockUnavailableError,
    acquire_dataset_lock,
    release_locks,
)
from feed_card_dataset.letterbox import (
    CANVAS_H,
    CANVAS_W,
    letterbox_meta,
)
from feed_card_dataset.model_pipeline import (
    evaluate_model,
    export_model,
    train_model,
    validate_training_dataset,
)
from feed_card_dataset.prepare_dataset import (
    _required_scale,
    convert_labels,
    prepare_dataset,
)


HOSTNAMES = {
    "x": "x.com",
    "weibo": "weibo.com",
    "zhihu": "www.zhihu.com",
    "reddit": "www.reddit.com",
    "producthunt": "www.producthunt.com",
}


def write_collected_sample(
    root: Path,
    stem: str,
    requested_url: str | None = None,
) -> None:
    shots = root / "raw" / "shots"
    labels = root / "raw" / "labels"
    reviews = root / "review"
    for directory in (shots, labels, reviews):
        directory.mkdir(parents=True, exist_ok=True)
    shot = shots / f"{stem}.png"
    color = tuple(hashlib.sha256(stem.encode()).digest()[:3])
    Image.new("RGB", (100, 50), color).save(shot)
    digest = hashlib.sha256(shot.read_bytes()).hexdigest()
    site, _, width, zoom, theme, _ = stem.split("_")
    hostname = HOSTNAMES[site]
    requested_url = requested_url or f"https://{hostname}/{stem}"
    (shots / f"{stem}.json").write_text(
        json.dumps(
            {
                "url": requested_url,
                "hostname": hostname,
                "outerWidth": int(width.removeprefix("w")),
                "theme": theme,
                "capture": {
                    "shotSha256": digest,
                    "shotSize": [100, 50],
                    "browserZoomPercent": int(zoom.removeprefix("zoom")),
                },
                "source": {
                    "requestedUrl": requested_url,
                    "finalUrl": requested_url,
                },
            }
        ),
        encoding="utf-8",
    )
    (labels / f"{stem}.txt").write_text(
        "0 0.500000 0.500000 0.400000 0.400000\n",
        encoding="utf-8",
    )
    Image.new("RGB", (50, 25), "white").save(reviews / f"{stem}.png")


def write_prepared_dataset(
    root: Path,
    splits: tuple[str, ...] = ("train", "val"),
    provenance: str = "dom_holdout",
) -> Path:
    for split in splits:
        image_dir = root / "images" / split
        label_dir = root / "labels" / split
        image_dir.mkdir(parents=True, exist_ok=True)
        label_dir.mkdir(parents=True, exist_ok=True)
        Image.new("RGB", (CANVAS_W, CANVAS_H), "white").save(
            image_dir / f"{split}.png"
        )
        (label_dir / f"{split}.txt").write_text(
            "0 0.500000 0.500000 0.400000 0.400000\n",
            encoding="utf-8",
        )
    data = root / "data.yaml"
    data.write_text(
        f'path: "{root.resolve()}"\n'
        "train: images/train\n"
        "val: images/val\n"
        "names:\n"
        "  0: content_block\n"
        f"validationProvenance: {provenance}\n",
        encoding="utf-8",
    )
    return data


class PrepareDatasetTest(unittest.TestCase):
    def test_required_scale_uses_the_extreme_geometric_center(self):
        self.assertAlmostEqual(_required_scale(50, 150), 0.7320508075688772)

    def test_prepare_validates_transforms_and_stratifies_samples(self):
        with tempfile.TemporaryDirectory() as directory:
            workspace = Path(directory)
            source = workspace / "feed_dataset"
            ensure_dataset_marker(source)
            stems = (
                "x_chrome_w1512_zoom100_light_00001",
                "x_chrome_w1512_zoom100_dark_00002",
                "weibo_chrome_w1728_zoom100_light_00001",
                "weibo_chrome_w1728_zoom100_dark_00002",
            )
            for stem in stems:
                write_collected_sample(source, stem)

            first = workspace / "feed_train_first"
            second = workspace / "feed_train_second"
            report = prepare_dataset(
                source,
                first,
                val_ratio=0.5,
                seed=7,
                review_count=10,
            )
            prepare_dataset(
                source,
                second,
                val_ratio=0.5,
                seed=7,
                review_count=10,
            )

            self.assertEqual(report["samples"], {"train": 2, "val": 2})
            self.assertEqual(report["validationProvenance"], "dom_holdout")
            self.assertEqual(len(list((first / "review").glob("*.png"))), 4)
            self.assertTrue((first / "data_x.yaml").is_file())
            self.assertTrue((first / "data_w1728.yaml").is_file())
            self.assertIn(
                f'path: "{first.resolve()}"',
                (first / "data.yaml").read_text(encoding="utf-8"),
            )
            self.assertIn(
                "val: splits/val_x.txt",
                (first / "data_x.yaml").read_text(encoding="utf-8"),
            )
            validate_training_dataset(first / "data_x.yaml")
            for split_list in (first / "splits").glob("*.txt"):
                paths = [
                    Path(line)
                    for line in split_list.read_text(encoding="utf-8").splitlines()
                ]
                self.assertTrue(paths)
                self.assertTrue(
                    all(path.is_file() and path.parent.name == "val" for path in paths)
                )
            for split in ("train", "val"):
                first_names = sorted(
                    path.name for path in (first / "images" / split).glob("*.png")
                )
                second_names = sorted(
                    path.name for path in (second / "images" / split).glob("*.png")
                )
                self.assertEqual(first_names, second_names)
                for image_path in (first / "images" / split).glob("*.png"):
                    with Image.open(image_path) as image:
                        self.assertEqual(image.size, (CANVAS_W, CANVAS_H))
                    label = first / "labels" / split / f"{image_path.stem}.txt"
                    self.assertEqual(
                        label.read_text(encoding="utf-8"),
                        "0 0.500000 0.500000 0.400000 0.336000\n",
                    )

    def test_prepare_generates_new_site_validation_groups(self):
        with tempfile.TemporaryDirectory() as directory:
            workspace = Path(directory)
            source = workspace / "feed_dataset"
            ensure_dataset_marker(source)
            for site in ("zhihu", "reddit", "producthunt"):
                for index in (1, 2):
                    write_collected_sample(
                        source,
                        f"{site}_chrome_w1512_zoom100_light_{index:05d}",
                        f"https://{HOSTNAMES[site]}/source-{index}",
                    )

            output = workspace / "feed_train"
            report = prepare_dataset(source, output, val_ratio=0.5, seed=3)

            for site in ("zhihu", "reddit", "producthunt"):
                self.assertTrue((output / f"data_{site}.yaml").is_file())
                self.assertEqual(report["strata"][f"{site}@1512"], {"train": 1, "val": 1})
                self.assertEqual(report["validationGroups"][site], 1)

    def test_split_keeps_each_source_url_in_one_partition(self):
        with tempfile.TemporaryDirectory() as directory:
            workspace = Path(directory)
            source = workspace / "feed_dataset"
            ensure_dataset_marker(source)
            source_urls = [
                f"https://x.com/example/status/{index}" for index in range(4)
            ]
            stems_by_source = {}
            for width in (1512, 1728):
                for index, source_url in enumerate(source_urls, 1):
                    stem = (
                        f"x_chrome_w{width}_zoom100_light_"
                        f"{width + index:05d}"
                    )
                    write_collected_sample(source, stem, source_url)
                    stems_by_source.setdefault(source_url, []).append(stem)

            output = workspace / "feed_train"
            prepare_dataset(source, output, val_ratio=0.5, seed=9)

            for stems in stems_by_source.values():
                partitions = {
                    split
                    for split in ("train", "val")
                    if any(
                        (output / "images" / split / f"{stem}.png").is_file()
                        for stem in stems
                    )
                }
                self.assertEqual(len(partitions), 1)

    def test_prepare_excludes_manifest_results_without_changing_source(self):
        with tempfile.TemporaryDirectory() as directory:
            workspace = Path(directory)
            source = workspace / "feed_dataset"
            ensure_dataset_marker(source)
            stems = [
                f"x_chrome_w1512_zoom100_light_{index:05d}"
                for index in range(1, 4)
            ]
            for stem in stems:
                write_collected_sample(source, stem)
            manifest = workspace / "confirmed.json"
            manifest.write_text(
                json.dumps({"results": [{"filename": f"{stems[0]}.png"}]}),
                encoding="utf-8",
            )

            output = workspace / "feed_train"
            report = prepare_dataset(
                source,
                output,
                val_ratio=0.5,
                exclude_manifest=manifest,
            )

            self.assertEqual(report["sourceSamples"], 3)
            self.assertEqual(report["excludedSamples"], 1)
            self.assertEqual(report["excludeManifest"], str(manifest.resolve()))
            self.assertEqual(report["samples"], {"train": 1, "val": 1})
            self.assertEqual(
                json.loads(
                    (output / "prepare-report.json").read_text(encoding="utf-8")
                )["excludedSamples"],
                1,
            )
            self.assertFalse(any(output.rglob(f"{stems[0]}.*")))
            self.assertTrue((source / "raw" / "shots" / f"{stems[0]}.png").is_file())

    def test_prepare_rejects_unknown_excluded_sample(self):
        with tempfile.TemporaryDirectory() as directory:
            workspace = Path(directory)
            source = workspace / "feed_dataset"
            ensure_dataset_marker(source)
            for index in range(1, 3):
                write_collected_sample(
                    source,
                    f"x_chrome_w1512_zoom100_light_{index:05d}",
                )
            manifest = workspace / "confirmed.json"
            manifest.write_text(
                json.dumps(
                    {
                        "results": [
                            {
                                "filename": "x_chrome_w1512_zoom100_light_99999.png"
                            }
                        ]
                    }
                ),
                encoding="utf-8",
            )

            with self.assertRaisesRegex(ValueError, "数据集外样本"):
                prepare_dataset(
                    source,
                    workspace / "feed_train",
                    exclude_manifest=manifest,
                )

    def test_query_distinguishes_requested_url_groups(self):
        with tempfile.TemporaryDirectory() as directory:
            workspace = Path(directory)
            source = workspace / "feed_dataset"
            ensure_dataset_marker(source)
            write_collected_sample(
                source,
                "x_chrome_w1512_zoom100_light_00001",
                "https://x.com/search?q=first",
            )
            write_collected_sample(
                source,
                "x_chrome_w1512_zoom100_light_00002",
                "https://x.com/search?q=second",
            )

            report = prepare_dataset(
                source,
                workspace / "feed_train",
                val_ratio=0.5,
            )
            self.assertEqual(report["samples"], {"train": 1, "val": 1})

    def test_prepare_rejects_filename_metadata_mismatch(self):
        with tempfile.TemporaryDirectory() as directory:
            workspace = Path(directory)
            source = workspace / "feed_dataset"
            ensure_dataset_marker(source)
            stems = (
                "x_chrome_w1512_zoom100_light_00001",
                "x_chrome_w1512_zoom100_light_00002",
            )
            for stem in stems:
                write_collected_sample(source, stem)
            meta_path = source / "raw" / "shots" / f"{stems[0]}.json"
            metadata = json.loads(meta_path.read_text(encoding="utf-8"))
            metadata["outerWidth"] = 1728
            meta_path.write_text(json.dumps(metadata), encoding="utf-8")

            with self.assertRaisesRegex(ValueError, "采集环境元数据不一致"):
                prepare_dataset(source, workspace / "feed_train")

    def test_label_conversion_applies_horizontal_and_vertical_padding(self):
        with tempfile.TemporaryDirectory() as directory:
            label = Path(directory) / "sample.txt"
            label.write_text(
                "0 0.250000 0.250000 0.200000 0.200000\n",
                encoding="utf-8",
            )
            self.assertEqual(
                convert_labels(label, letterbox_meta(100, 100)),
                "0 0.351190 0.250000 0.119048 0.200000\n",
            )
            self.assertEqual(
                convert_labels(label, letterbox_meta(100, 50)),
                "0 0.250000 0.290000 0.200000 0.168000\n",
            )

    def test_active_collection_lock_blocks_preparation(self):
        with tempfile.TemporaryDirectory() as directory:
            workspace = Path(directory)
            source = workspace / "feed_dataset"
            ensure_dataset_marker(source)
            handles = acquire_dataset_lock(source)
            try:
                with self.assertRaises(LockUnavailableError):
                    prepare_dataset(source, workspace / "feed_train")
            finally:
                release_locks(handles)

    def test_duplicate_images_and_existing_output_are_refused(self):
        with tempfile.TemporaryDirectory() as directory:
            workspace = Path(directory)
            source = workspace / "feed_dataset"
            ensure_dataset_marker(source)
            first = "x_chrome_w1512_zoom100_light_00001"
            second = "x_chrome_w1512_zoom100_dark_00002"
            write_collected_sample(source, first)
            write_collected_sample(source, second)
            first_shot = source / "raw" / "shots" / f"{first}.png"
            second_shot = source / "raw" / "shots" / f"{second}.png"
            second_shot.write_bytes(first_shot.read_bytes())
            second_meta = source / "raw" / "shots" / f"{second}.json"
            metadata = json.loads(second_meta.read_text(encoding="utf-8"))
            metadata["capture"]["shotSha256"] = hashlib.sha256(
                second_shot.read_bytes()
            ).hexdigest()
            second_meta.write_text(json.dumps(metadata), encoding="utf-8")

            with self.assertRaisesRegex(ValueError, "截图重复"):
                prepare_dataset(source, workspace / "duplicate_output")

            existing = workspace / "feed_train"
            existing.mkdir()
            sentinel = existing / "keep.txt"
            sentinel.write_text("keep", encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "输出目录已存在"):
                prepare_dataset(source, existing)
            self.assertEqual(sentinel.read_text(encoding="utf-8"), "keep")


class FakeYOLO:
    instances = []

    def __init__(self, model):
        self.model = model
        self.calls = []
        self.__class__.instances.append(self)

    def train(self, **kwargs):
        self.calls.append(("train", kwargs))
        return types.SimpleNamespace(save_dir=Path(kwargs["project"]) / kwargs["name"])

    def val(self, **kwargs):
        self.calls.append(("val", kwargs))
        return types.SimpleNamespace(
            box=types.SimpleNamespace(
                mp=0.91,
                mr=0.92,
                map50=0.93,
                map=0.64,
            )
        )

    def export(self, **kwargs):
        self.calls.append(("export", kwargs))
        weights = Path(self.model)
        if kwargs["format"] == "onnx":
            destination = weights.with_suffix(".onnx")
            destination.write_bytes(b"fake")
            return str(destination)
        destination = weights.with_suffix(".mlpackage")
        destination.mkdir()
        return str(destination)


def fake_onnx_module(shape=(1, 3, 800, 1344)):
    dimensions = [
        types.SimpleNamespace(dim_value=value, dim_param="") for value in shape
    ]
    graph_input = types.SimpleNamespace(
        type=types.SimpleNamespace(
            tensor_type=types.SimpleNamespace(
                shape=types.SimpleNamespace(dim=dimensions)
            )
        )
    )
    model = types.SimpleNamespace(
        graph=types.SimpleNamespace(input=[graph_input])
    )
    return types.SimpleNamespace(
        load=lambda _: model,
        checker=types.SimpleNamespace(check_model=lambda _: None),
    )


def fake_coremltools_module():
    image_type = types.SimpleNamespace(width=1344, height=800)
    feature_type = types.SimpleNamespace(
        HasField=lambda name: name == "imageType",
        imageType=image_type,
        multiArrayType=types.SimpleNamespace(shape=[]),
    )
    spec = types.SimpleNamespace(
        description=types.SimpleNamespace(
            input=[types.SimpleNamespace(type=feature_type)]
        )
    )
    return types.SimpleNamespace(
        models=types.SimpleNamespace(
            MLModel=lambda _: types.SimpleNamespace(get_spec=lambda: spec)
        )
    )


class ModelPipelineTest(unittest.TestCase):
    def setUp(self):
        FakeYOLO.instances.clear()

    def test_train_and_evaluate_use_documented_rectangular_configuration(self):
        with tempfile.TemporaryDirectory() as directory:
            workspace = Path(directory)
            data = write_prepared_dataset(workspace / "feed_train")
            fake_ultralytics = types.SimpleNamespace(YOLO=FakeYOLO)
            with patch.dict(sys.modules, {"ultralytics": fake_ultralytics}):
                train_model(
                    data,
                    model="yolov8n.yaml",
                    epochs=1,
                    batch=1,
                    device="cpu",
                    project=workspace / "runs",
                    name="smoke",
                )
                weights = workspace / "best.pt"
                weights.write_bytes(b"fake")
                evaluate_model(weights, data, device="cpu")

            train_call = FakeYOLO.instances[0].calls[0]
            self.assertEqual(train_call[0], "train")
            self.assertEqual(
                train_call[1],
                {
                    "data": str(data.resolve()),
                    "epochs": 1,
                    "imgsz": 1344,
                    "rect": True,
                    "batch": 1,
                    "device": "cpu",
                    "patience": 30,
                    "mosaic": 0.0,
                    "mixup": 0.0,
                    "hsv_h": 0.0,
                    "degrees": 0.0,
                    "flipud": 0.0,
                    "fliplr": 0.0,
                    "scale": 0.55,
                    "translate": 0.1,
                    "project": str((workspace / "runs").resolve()),
                    "name": "smoke",
                },
            )
            self.assertEqual(
                FakeYOLO.instances[1].calls[0],
                (
                    "val",
                    {
                        "data": str(data.resolve()),
                        "imgsz": 1344,
                        "rect": True,
                        "device": "cpu",
                    },
                ),
            )

    def test_dataset_validation_rejects_tampered_yaml_contract(self):
        with tempfile.TemporaryDirectory() as directory:
            data = write_prepared_dataset(Path(directory) / "feed_train")
            data.write_text(
                data.read_text(encoding="utf-8").replace(
                    "  0: content_block",
                    "  0: wrong_class",
                ),
                encoding="utf-8",
            )
            with self.assertRaisesRegex(ValueError, "data.yaml 结构无效"):
                validate_training_dataset(data)

    def test_evaluation_accepts_an_independent_val_only_snapshot(self):
        with tempfile.TemporaryDirectory() as directory:
            workspace = Path(directory)
            data = write_prepared_dataset(
                workspace / "manual_validation",
                splits=("val",),
                provenance="manual_independent",
            )
            weights = workspace / "best.pt"
            weights.write_bytes(b"fake")
            fake_ultralytics = types.SimpleNamespace(YOLO=FakeYOLO)
            with patch.dict(sys.modules, {"ultralytics": fake_ultralytics}):
                evaluate_model(weights, data, device="cpu")
            self.assertEqual(FakeYOLO.instances[0].calls[0][0], "val")

    def test_export_validates_static_onnx_and_coreml_input_shapes(self):
        with tempfile.TemporaryDirectory() as directory:
            weights = Path(directory) / "best.pt"
            weights.write_bytes(b"fake")
            modules = {
                "ultralytics": types.SimpleNamespace(YOLO=FakeYOLO),
                "onnx": fake_onnx_module(),
                "coremltools": fake_coremltools_module(),
            }
            with patch.dict(sys.modules, modules):
                exported = export_model(
                    weights,
                    formats=("onnx", "coreml"),
                )

            self.assertEqual(set(exported), {"onnx", "coreml"})
            self.assertEqual(
                FakeYOLO.instances[0].calls,
                [
                    (
                        "export",
                        {
                            "format": "onnx",
                            "opset": 17,
                            "imgsz": (800, 1344),
                            "nms": False,
                            "simplify": False,
                        },
                    ),
                    (
                        "export",
                        {
                            "format": "coreml",
                            "imgsz": (800, 1344),
                            "nms": True,
                            "conf": 0.15,
                            "iou": 0.3,
                        },
                    ),
                ],
            )

    def test_export_rejects_wrong_onnx_input_shape(self):
        with tempfile.TemporaryDirectory() as directory:
            weights = Path(directory) / "best.pt"
            weights.write_bytes(b"fake")
            modules = {
                "ultralytics": types.SimpleNamespace(YOLO=FakeYOLO),
                "onnx": fake_onnx_module((1, 3, 1344, 1344)),
            }
            with patch.dict(sys.modules, modules):
                with self.assertRaisesRegex(
                    ValueError,
                    r"\[1, 3, 1344, 1344\].*\[1, 3, 800, 1344\]",
                ):
                    export_model(weights, formats=("onnx",))


if __name__ == "__main__":
    unittest.main()
