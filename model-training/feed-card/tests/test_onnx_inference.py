import json
import tempfile
import types
import unittest
from pathlib import Path
from unittest.mock import patch

import numpy as np
from PIL import Image

from feed_card_dataset.onnx_inference import (
    _create_session,
    box_iou,
    decode_predictions,
    non_max_suppression,
    predict_image,
)


class FakeSession:
    def __init__(self, output):
        self.output = output
        self.input = type(
            "Input",
            (),
            {"name": "images", "shape": [1, 3, 800, 1344]},
        )()

    def get_inputs(self):
        return [self.input]

    def get_providers(self):
        return ["CPUExecutionProvider"]

    def run(self, _, inputs):
        tensor = inputs["images"]
        if tensor.shape != (1, 3, 800, 1344) or tensor.dtype != np.float32:
            raise AssertionError("unexpected model input")
        return [self.output]


class FakeCoreMLModel:
    def __init__(self, coordinates, confidence):
        self.coordinates = coordinates
        self.confidence = confidence

    def predict(self, inputs):
        image = inputs["image"]
        if image.size != (1344, 800):
            raise AssertionError("unexpected CoreML image input")
        if inputs["confidenceThreshold"] != 0.15:
            raise AssertionError("unexpected confidence threshold")
        if inputs["iouThreshold"] != 0.3:
            raise AssertionError("unexpected IoU threshold")
        return {
            "coordinates": self.coordinates,
            "confidence": self.confidence,
        }


class OnnxInferenceTest(unittest.TestCase):
    def test_session_falls_back_to_cpu_when_coreml_initialization_fails(self):
        calls = []

        def create_session(_, providers):
            calls.append(providers)
            if "CoreMLExecutionProvider" in providers:
                raise Exception("CoreML unavailable")
            return "cpu-session"

        runtime = types.SimpleNamespace(
            get_available_providers=lambda: [
                "CoreMLExecutionProvider",
                "CPUExecutionProvider",
            ],
            InferenceSession=create_session,
        )
        with patch(
            "feed_card_dataset.onnx_inference._runtime_module",
            return_value=runtime,
        ):
            session = _create_session(Path("best.onnx"))

        self.assertEqual(session, "cpu-session")
        self.assertEqual(
            calls,
            [
                ["CoreMLExecutionProvider", "CPUExecutionProvider"],
                ["CPUExecutionProvider"],
            ],
        )

    def test_decode_and_nms_filter_low_scores_and_overlapping_boxes(self):
        output = np.array(
            [
                [
                    [500, 510, 900],
                    [400, 400, 400],
                    [200, 200, 100],
                    [100, 100, 100],
                    [0.9, 0.8, 0.1],
                ]
            ],
            dtype=np.float32,
        )
        candidates = decode_predictions(output, 0.15)

        self.assertEqual(len(candidates), 2)
        self.assertGreater(box_iou(candidates[0][0], candidates[1][0]), 0.3)
        self.assertEqual(non_max_suppression(candidates, 0.3), [candidates[0]])

    def test_decode_accepts_candidate_first_output_and_rejects_wrong_contract(self):
        candidate_first = np.array(
            [[[100, 100, 20, 20, 0.5], [200, 200, 30, 30, 0.6]]],
            dtype=np.float32,
        )
        self.assertEqual(len(decode_predictions(candidate_first, 0.15)), 2)
        with self.assertRaisesRegex(ValueError, "5 个通道"):
            decode_predictions(np.zeros((1, 6, 10), dtype=np.float32), 0.15)

    def test_predict_writes_annotated_image_and_json_with_partial_flag(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            model = root / "best.onnx"
            model.write_bytes(b"fake")
            image = root / "shot.png"
            Image.new("RGB", (1344, 800), "white").save(image)
            output = np.array(
                [
                    [
                        [500, 510, 200],
                        [400, 400, 4],
                        [200, 200, 100],
                        [100, 100, 20],
                        [0.9, 0.8, 0.7],
                    ]
                ],
                dtype=np.float32,
            )
            destination = root / "predictions" / "shot.png"
            with patch(
                "feed_card_dataset.onnx_inference._create_session",
                return_value=FakeSession(output),
            ):
                report = predict_image(model, image, destination)

            self.assertTrue(destination.is_file())
            saved = json.loads(
                destination.with_suffix(".json").read_text(encoding="utf-8")
            )
            self.assertEqual(report, saved)
            self.assertEqual(report["candidatesAfterConfidence"], 3)
            self.assertEqual(report["detectionsAfterNms"], 2)
            self.assertEqual(report["accepted"], 1)
            self.assertEqual(
                [item["accepted"] for item in report["detections"]],
                [True, False],
            )

    def test_predict_coreml_accepts_zero_padding_and_reports_80_column_contract(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            model = root / "best.mlpackage"
            model.mkdir()
            image = root / "shot.png"
            Image.new("RGB", (1344, 800), "white").save(image)
            coordinates = np.array(
                [[0.5, 0.5, 0.25, 0.25], [0.5, 0.01, 0.1, 0.02]],
                dtype=np.float32,
            )
            confidence = np.zeros((2, 80), dtype=np.float32)
            confidence[:, 0] = [0.9, 0.7]
            destination = root / "predictions" / "shot.png"
            loaded = (
                FakeCoreMLModel(coordinates, confidence),
                {
                    "trainedClassNames": ["content_block"],
                    "nmsClassLabelCount": 80,
                },
                "CoreML:CPU_ONLY",
            )
            with patch(
                "feed_card_dataset.onnx_inference._load_coreml_model",
                return_value=loaded,
            ):
                report = predict_image(model, image, destination)

            self.assertEqual(report["backend"], "coreml")
            self.assertEqual(report["provider"], "CoreML:CPU_ONLY")
            self.assertEqual(
                report["coremlClassPadding"],
                {
                    "trainedClassCount": 1,
                    "confidenceColumns": 80,
                    "nmsClassLabelCount": 80,
                    "paddingColumns": 79,
                    "paddingExpected": True,
                    "paddingRule": "coreml_nms_multiple_of_80",
                    "paddedConfidenceMax": 0.0,
                    "valid": True,
                },
            )
            self.assertEqual(report["detectionsAfterNms"], 2)
            self.assertEqual(report["accepted"], 1)
            self.assertEqual(report["detections"][0]["className"], "content_block")

    def test_predict_coreml_rejects_nonzero_padded_class_confidence(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            model = root / "best.mlpackage"
            model.mkdir()
            image = root / "shot.png"
            Image.new("RGB", (1344, 800), "white").save(image)
            confidence = np.zeros((1, 80), dtype=np.float32)
            confidence[0, 0] = 0.9
            confidence[0, 1] = 0.2
            loaded = (
                FakeCoreMLModel(
                    np.array([[0.5, 0.5, 0.25, 0.25]], dtype=np.float32),
                    confidence,
                ),
                {
                    "trainedClassNames": ["content_block"],
                    "nmsClassLabelCount": 80,
                },
                "CoreML:CPU_ONLY",
            )
            with patch(
                "feed_card_dataset.onnx_inference._load_coreml_model",
                return_value=loaded,
            ):
                with self.assertRaisesRegex(ValueError, "类别填充校验失败"):
                    predict_image(model, image, root / "prediction.png")

    def test_predict_coreml_rejects_unexpected_training_classes(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            model = root / "best.mlpackage"
            model.mkdir()
            image = root / "shot.png"
            Image.new("RGB", (1344, 800), "white").save(image)
            loaded = (
                FakeCoreMLModel(
                    np.array([[0.5, 0.5, 0.25, 0.25]], dtype=np.float32),
                    np.array([[0.9]], dtype=np.float32),
                ),
                {
                    "trainedClassNames": ["unexpected"],
                    "nmsClassLabelCount": 1,
                },
                "CoreML:CPU_ONLY",
            )
            with patch(
                "feed_card_dataset.onnx_inference._load_coreml_model",
                return_value=loaded,
            ):
                with self.assertRaisesRegex(ValueError, "训练类别"):
                    predict_image(model, image, root / "prediction.png")

    def test_predict_refuses_output_symlink(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            model = root / "best.onnx"
            model.write_bytes(b"fake")
            image = root / "shot.png"
            Image.new("RGB", (1344, 800), "white").save(image)
            target = root / "target.png"
            target.write_bytes(b"keep")
            output = root / "prediction.png"
            output.symlink_to(target)

            with self.assertRaisesRegex(ValueError, "符号链接"):
                predict_image(model, image, output)
            self.assertEqual(target.read_bytes(), b"keep")


if __name__ == "__main__":
    unittest.main()
