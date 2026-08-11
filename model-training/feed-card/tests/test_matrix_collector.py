import hashlib
import io
import json
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest.mock import patch

from PIL import Image

import feed_card_dataset.matrix_collector as matrix_module
from feed_card_dataset.matrix_collector import (
    V1_MATRIX,
    CollectionCombination,
    combination_complete,
    collector_command,
    run_matrix,
)


def write_complete_sample(
    root: Path,
    combination: CollectionCombination,
    site: str,
    index: int,
) -> None:
    shots = root / "raw" / "shots"
    labels = root / "raw" / "labels"
    reviews = root / "review"
    for path in (shots, labels, reviews):
        path.mkdir(parents=True, exist_ok=True)
    stem = f"{site}_{combination.batch}_{index:05d}"
    shot = shots / f"{stem}.png"
    color = (index * 30, 60 if site == "x" else 120, combination.zoom)
    Image.new("RGB", (10, 8), color).save(shot)
    digest = hashlib.sha256(shot.read_bytes()).hexdigest()
    (shots / f"{stem}.json").write_text(
        json.dumps(
            {
                "outerWidth": combination.width,
                "outerHeight": combination.height,
                "theme": combination.theme,
                "capture": {
                    "shotSha256": digest,
                    "shotSize": [10, 8],
                    "browserZoomPercent": combination.zoom,
                },
            }
        ),
        encoding="utf-8",
    )
    (labels / f"{stem}.txt").write_text(
        "0 0.500000 0.500000 0.400000 0.400000\n",
        encoding="utf-8",
    )
    Image.new("RGB", (5, 4), "white").save(reviews / f"{stem}.png")


def write_test_urls(root: Path) -> Path:
    urls = root / "urls.txt"
    urls.write_text(
        "https://x.com/home\nhttps://weibo.com/hot/weibo/102803\n",
        encoding="utf-8",
    )
    return urls


class MatrixCollectorTest(unittest.TestCase):
    def test_streamed_child_output_is_preserved(self):
        console = io.StringIO()
        command = [sys.executable, "-u", "-c", "import sys; print('child-out'); print('child-error', file=sys.stderr)"]

        with redirect_stdout(console):
            result = matrix_module.stream_subprocess(command, check=False)

        self.assertEqual(result.returncode, 0)
        self.assertIn("child-out", console.getvalue())
        self.assertIn("child-error", console.getvalue())

    def test_cli_writes_each_execution_to_an_independent_log(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            urls = root / "urls.txt"
            out = root / "feed_dataset"
            urls.write_text("https://x.com/home\n", encoding="utf-8")
            console_out = io.StringIO()
            console_error = io.StringIO()

            def fake_run_matrix(*args, **kwargs):
                print("matrix-output")
                print("collector-error", file=sys.stderr)
                return 0

            argv = ["feed-card-collect-matrix", "--urls", str(urls), "--out", str(out), "--browser-window-id", "42"]
            with (
                patch("feed_card_dataset.matrix_collector.sys.argv", argv),
                patch("feed_card_dataset.matrix_collector.run_matrix", side_effect=fake_run_matrix),
                redirect_stdout(console_out),
                redirect_stderr(console_error),
            ):
                self.assertEqual(matrix_module.main(), 0)

            logs = list((root / "collection_logs").glob("feed-card-collect-matrix-*.log"))
            self.assertEqual(len(logs), 1)
            content = logs[0].read_text(encoding="utf-8")
            self.assertIn("matrix-output", content)
            self.assertIn("collector-error", content)
            self.assertIn(str(logs[0]), console_out.getvalue())
            self.assertIn("matrix-output", console_out.getvalue())
            self.assertIn("collector-error", console_error.getvalue())

    def test_cli_rejects_non_positive_browser_window_id(self):
        argv = [
            "feed-card-collect-matrix",
            "--dry-run",
            "--browser-window-id",
            "0",
        ]
        with (
            patch("feed_card_dataset.matrix_collector.sys.argv", argv),
            patch("feed_card_dataset.matrix_collector.run_matrix") as run,
            redirect_stderr(io.StringIO()),
            self.assertRaises(SystemExit) as raised,
        ):
            matrix_module.main()

        self.assertEqual(raised.exception.code, 2)
        run.assert_not_called()

    def test_cli_rejects_non_positive_pilot_target(self):
        argv = ["feed-card-collect-matrix", "--target-per-site", "0"]
        with (
            patch("feed_card_dataset.matrix_collector.sys.argv", argv),
            patch("feed_card_dataset.matrix_collector.run_matrix") as run,
            redirect_stderr(io.StringIO()),
            self.assertRaises(SystemExit) as raised,
        ):
            matrix_module.main()

        self.assertEqual(raised.exception.code, 2)
        run.assert_not_called()

    def test_v1_matrix_has_24_unique_balanced_combinations(self):
        self.assertEqual(len(V1_MATRIX), 24)
        self.assertEqual(len({item.batch for item in V1_MATRIX}), 24)
        for width in (1512, 1728, 1920, 2560):
            self.assertEqual(
                sum(
                    item.target_per_site
                    for item in V1_MATRIX
                    if item.width == width
                ),
                100,
            )
        self.assertEqual(
            {
                (item.width, item.display)
                for item in V1_MATRIX
            },
            {
                (1512, "main"),
                (1728, "main"),
                (1920, "secondary"),
                (2560, "secondary"),
            },
        )

    def test_matrix_derives_new_sites_from_url_file(self):
        combination = CollectionCombination(1512, 855, "main", 100, "light", 1, 1)
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            urls = root / "new-sites.txt"
            urls.write_text(
                "https://www.zhihu.com/follow\n"
                "https://www.reddit.com/r/technology/\n"
                "https://www.producthunt.com/topics/tech?order=recent_launches\n",
                encoding="utf-8",
            )
            for index, site in enumerate(("zhihu", "reddit", "producthunt"), 1):
                write_complete_sample(root, combination, site, index)

            output = io.StringIO()
            with redirect_stdout(output):
                self.assertEqual(
                    run_matrix(
                        urls,
                        root,
                        browser_window_id=42,
                        dry_run=True,
                        combinations=(combination,),
                    ),
                    0,
                )

            self.assertIn('"pending": 0', output.getvalue())
            self.assertIn('"skipped": 1', output.getvalue())

    def test_dry_run_requires_url_file(self):
        with tempfile.TemporaryDirectory() as directory:
            missing = Path(directory) / "missing.txt"
            argv = ["feed-card-collect-matrix", "--urls", str(missing), "--dry-run"]
            with (
                patch("feed_card_dataset.matrix_collector.sys.argv", argv),
                redirect_stderr(io.StringIO()),
                self.assertRaises(SystemExit) as raised,
            ):
                matrix_module.main()

        self.assertEqual(raised.exception.code, 2)

    def test_matrix_raises_attempt_limit_when_site_has_few_urls(self):
        combination = CollectionCombination(1512, 855, "main", 100, "light", 4, 35)
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            urls = root / "few-urls.txt"
            urls.write_text(
                "\n".join(f"https://www.zhihu.com/question/{index}" for index in range(1, 5)) + "\n",
                encoding="utf-8",
            )
            output = io.StringIO()
            with redirect_stdout(output):
                self.assertEqual(
                    run_matrix(
                        urls,
                        root / "feed_dataset",
                        browser_window_id=42,
                        dry_run=True,
                        combinations=(combination,),
                    ),
                    0,
                )

        self.assertIn("--samples-per-url 9", output.getvalue())

    def test_matrix_can_override_each_combination_target_for_pilot(self):
        combination = CollectionCombination(1512, 855, "main", 100, "light", 4, 35)
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            urls = root / "pilot.txt"
            urls.write_text("https://www.zhihu.com/follow\n", encoding="utf-8")
            output = io.StringIO()
            with redirect_stdout(output):
                self.assertEqual(
                    run_matrix(
                        urls,
                        root / "pilot",
                        browser_window_id=42,
                        dry_run=True,
                        target_per_site=1,
                        combinations=(combination,),
                    ),
                    0,
                )

        self.assertIn("--target-per-site 1", output.getvalue())

    def test_collector_command_contains_the_fixed_environment(self):
        combination = V1_MATRIX[0]
        command = collector_command(
            combination,
            Path("urls.txt"),
            Path("feed_dataset"),
            42,
            87,
        )
        self.assertIn(combination.batch, command)
        self.assertIn(combination.display, command)
        self.assertIn(str(combination.width), command)
        self.assertIn(str(combination.height), command)
        self.assertIn(str(combination.zoom), command)
        self.assertIn(combination.theme, command)
        self.assertEqual(command[-2:], ["--browser-window-id", "42"])

    def test_default_window_is_selected_after_confirmation(self):
        combination = CollectionCombination(
            1920,
            1050,
            "secondary",
            100,
            "light",
            1,
            1,
        )
        events = []
        prompts = []

        def prompt(message):
            events.append("prompt")
            prompts.append(message)

        def select_window():
            events.append("window")
            return 42

        def runner(command, check):
            self.assertFalse(check)
            self.assertEqual(command[-2:], ["--browser-window-id", "42"])
            events.append("runner")
            return type("Result", (), {"returncode": 4})()

        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            with (
                patch(
                    "feed_card_dataset.matrix_collector.front_window_id",
                    side_effect=select_window,
                ),
                redirect_stdout(io.StringIO()),
                redirect_stderr(io.StringIO()),
            ):
                returncode = run_matrix(
                    write_test_urls(root),
                    root,
                    combinations=(combination,),
                    runner=runner,
                    prompt=prompt,
                )

        self.assertEqual(returncode, 4)
        self.assertEqual(events, ["prompt", "window", "runner"])
        self.assertIn("目标 Chrome 窗口置于最前", prompts[0])

    def test_default_window_selection_failure_is_structured(self):
        combination = CollectionCombination(
            1920,
            1050,
            "secondary",
            100,
            "light",
            1,
            1,
        )
        error_output = io.StringIO()

        def runner(*_args, **_kwargs):
            self.fail("窗口选择失败后不应启动采集器")

        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            with (
                patch(
                    "feed_card_dataset.matrix_collector.front_window_id",
                    side_effect=subprocess.CalledProcessError(
                        1,
                        ["osascript"],
                    ),
                ),
                redirect_stdout(io.StringIO()),
                redirect_stderr(error_output),
            ):
                returncode = run_matrix(
                    write_test_urls(root),
                    root,
                    combinations=(combination,),
                    runner=runner,
                    prompt=lambda _: None,
                )

        self.assertEqual(returncode, 2)
        self.assertIn('"status": "window_selection_error"', error_output.getvalue())

    def test_completed_warning_continues_and_incomplete_failure_stops(self):
        first = CollectionCombination(1512, 855, "main", 100, "light", 1, 1)
        second = CollectionCombination(1728, 988, "main", 100, "light", 1, 1)
        third = CollectionCombination(
            1920,
            1050,
            "secondary",
            100,
            "dark",
            1,
            1,
        )
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            urls = write_test_urls(root)
            for index, site in enumerate(("x", "weibo"), 1):
                write_complete_sample(root, first, site, index)

            calls = []
            prompts = []

            def runner(command, check):
                self.assertFalse(check)
                calls.append(command)
                if len(calls) == 1:
                    for index, site in enumerate(("x", "weibo"), 1):
                        write_complete_sample(root, second, site, index)
                    returncode = 1
                else:
                    returncode = 4
                return type("Result", (), {"returncode": returncode})()

            with redirect_stdout(io.StringIO()), redirect_stderr(io.StringIO()):
                returncode = run_matrix(
                    urls,
                    root,
                    browser_window_id=42,
                    combinations=(first, second, third),
                    runner=runner,
                    prompt=prompts.append,
                )

        self.assertEqual(returncode, 4)
        self.assertEqual(len(calls), 2)
        self.assertEqual(len(prompts), 2)
        self.assertNotIn(first.batch, calls[0])
        self.assertIn(second.batch, calls[0])
        self.assertIn(third.batch, calls[1])

    def test_corrupt_four_file_sample_does_not_complete_combination(self):
        combination = CollectionCombination(
            1512,
            855,
            "main",
            100,
            "light",
            1,
            1,
        )
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            shots = root / "raw" / "shots"
            labels = root / "raw" / "labels"
            reviews = root / "review"
            for path in (shots, labels, reviews):
                path.mkdir(parents=True)
            for index, site in enumerate(("x", "weibo"), 1):
                stem = f"{site}_{combination.batch}_{index:05d}"
                (shots / f"{stem}.png").write_bytes(b"not-png")
                (shots / f"{stem}.json").write_text("{}", encoding="utf-8")
                (labels / f"{stem}.txt").write_text("label", encoding="utf-8")
                (reviews / f"{stem}.png").write_bytes(b"not-png")

            self.assertFalse(
                combination_complete(root, combination, frozenset(("x", "weibo")))
            )

    def test_success_without_valid_quota_stops(self):
        combination = CollectionCombination(
            1512,
            855,
            "main",
            100,
            "light",
            1,
            1,
        )
        calls = []

        def runner(command, check):
            calls.append(command)
            return type("Result", (), {"returncode": 0})()

        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            with redirect_stdout(io.StringIO()), redirect_stderr(io.StringIO()):
                returncode = run_matrix(
                    write_test_urls(root),
                    root,
                    browser_window_id=42,
                    combinations=(combination,),
                    runner=runner,
                    prompt=lambda _: None,
                )

        self.assertEqual(returncode, 1)
        self.assertEqual(len(calls), 1)


if __name__ == "__main__":
    unittest.main()
