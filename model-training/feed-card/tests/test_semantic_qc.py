import json
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from PIL import Image

from feed_card_dataset.semantic_qc import invoke_codex, run_qc


class SemanticQcTest(unittest.TestCase):
    def test_batches_resumes_and_writes_suspect_summary(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            reviews = root / "review"
            output = root / "qc"
            reviews.mkdir()
            for index in range(3):
                Image.new("RGB", (20, 10), (index * 40, 0, 0)).save(reviews / f"sample-{index}.png")
            calls = []

            def invoker(images, model, schema, response, timeout, log):
                calls.append([path.name for path in images])
                log.parent.mkdir(parents=True, exist_ok=True)
                log.write_text("# fake Codex call\n", encoding="utf-8")
                return {"results": [{"filename": path.name, "verdict": "suspect" if path.name == "sample-1.png" else "ok", "missing": 1 if path.name == "sample-1.png" else 0, "extra": [], "bad_edges": [], "note": "漏框" if path.name == "sample-1.png" else ""} for path in images]}

            report = run_qc(reviews, output, batch_size=2, workers=1, expected_count=3, invoker=invoker)
            self.assertEqual(report["status"], "complete")
            self.assertEqual(report["ok"], 2)
            self.assertEqual(report["suspect"], 1)
            self.assertEqual(len(calls), 2)
            suspects = json.loads((output / "suspect.json").read_text(encoding="utf-8"))
            self.assertEqual([item["filename"] for item in suspects["results"]], ["sample-1.png"])
            self.assertTrue((output / suspects["results"][0]["codexCliLog"]).is_file())

            resumed = run_qc(reviews, output, batch_size=2, workers=1, expected_count=3, invoker=lambda *args: self.fail("resume should not call Codex"))
            self.assertEqual(resumed["codexCliLogDirs"], report["codexCliLogDirs"])

    def test_run_qc_preserves_failed_and_successful_codex_calls(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            reviews = root / "review"
            output = root / "qc"
            reviews.mkdir()
            Image.new("RGB", (20, 10), "white").save(reviews / "sample.png")
            raw_response = '{"results": [{"filename": "sample.png", "verdict": "ok", "missing": 0, "extra": [], "bad_edges": [], "note": ""}]}\n'
            calls = 0

            def fake_run(command, *, input, capture_output, text, timeout):
                nonlocal calls
                calls += 1
                if calls == 1:
                    return subprocess.CompletedProcess(command, 1, stdout="first stdout\n", stderr="first stderr\n")
                response = Path(command[command.index("--output-last-message") + 1])
                response.write_text(raw_response, encoding="utf-8")
                return subprocess.CompletedProcess(command, 0, stdout="second stdout\n", stderr="second stderr\n")

            with (
                patch("feed_card_dataset.semantic_qc.subprocess.run", side_effect=fake_run),
                patch("feed_card_dataset.semantic_qc.time.sleep") as sleep,
            ):
                report = run_qc(reviews, output, model="test-model", batch_size=1, workers=1, timeout=30, retries=2)

            logs = sorted(Path(report["codexCliLogDirs"][0]).glob("*.md"))
            self.assertEqual(len(logs), 2)
            failed = logs[0].read_text(encoding="utf-8")
            succeeded = logs[1].read_text(encoding="utf-8")
            self.assertIn("状态：调用失败", failed)
            self.assertIn("codex -a never exec", failed)
            self.assertIn("附件顺序与文件名", failed)
            self.assertIn("first stdout", failed)
            self.assertIn("first stderr", failed)
            self.assertIn("将在 2 秒后执行第 2 次尝试", failed)
            self.assertIn("状态：响应已解析", succeeded)
            self.assertIn(raw_response.strip(), succeeded)
            self.assertIn("second stdout", succeeded)
            self.assertIn("second stderr", succeeded)
            self.assertIn("结构校验和图片 SHA-256 复检通过", succeeded)
            result = json.loads((output / "results" / "sample.json").read_text(encoding="utf-8"))
            self.assertEqual((output / result["codexCliLog"]).resolve(), logs[1].resolve())
            self.assertEqual(result["qcPolicySha256"], report["qcPolicySha256"])
            sleep.assert_called_once_with(2)

    def test_response_survives_final_log_write_failure(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            image = root / "sample.png"
            schema = root / "schema.json"
            response = root / "response.json"
            Image.new("RGB", (20, 10), "white").save(image)
            schema.write_text("{}\n", encoding="utf-8")

            def fake_run(command, **kwargs):
                response.write_text('{"results": []}\n', encoding="utf-8")
                return subprocess.CompletedProcess(command, 0, stdout="", stderr="")

            with (
                patch("feed_card_dataset.semantic_qc.subprocess.run", side_effect=fake_run),
                patch("feed_card_dataset.semantic_qc._write_codex_log", side_effect=[None, OSError("disk full")]),
                self.assertRaisesRegex(OSError, "disk full"),
            ):
                invoke_codex([image], "test-model", schema, response, 30, root / "call.md")

            self.assertTrue(response.is_file())


if __name__ == "__main__":
    unittest.main()
