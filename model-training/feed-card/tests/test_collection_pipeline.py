import copy
import hashlib
import io
import json
import tempfile
import unittest
from argparse import Namespace
from collections import Counter
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest.mock import patch

from PIL import Image

import feed_card_dataset.capture as capture_module
from feed_card_dataset.capture import main as capture_main, same
from feed_card_dataset.collector import (
    EnvironmentMismatchError,
    check_expected,
    main as collector_main,
    display_bounds,
    existing_batch_successes,
    existing_hashes,
    is_top_sample,
    min_cards_for_url,
    next_index,
    order_urls,
    read_urls,
    set_window_size,
    site_target_status,
)
from feed_card_dataset.dataset_lock import (
    LockUnavailableError,
    acquire_collection_locks,
    acquire_dataset_lock,
    release_locks,
)
from feed_card_dataset.dataset_integrity import DATASET_MARKER
from feed_card_dataset.geometry import validate_capture_geometry
from feed_card_dataset.yolo_labels import (
    convert,
    main as label_main,
    render_review,
)


def write_collected_sample(
    out_dir: Path,
    stem: str,
    *,
    url: str,
    width: int = 1512,
    height: int = 855,
    zoom: int = 100,
    theme: str = "light",
    scroll_y: int = 0,
) -> None:
    out_dir.mkdir(parents=True, exist_ok=True)
    (out_dir / f"{stem}.png").write_bytes(b"png")
    (out_dir / f"{stem}.json").write_text(
        json.dumps(
            {
                "url": url,
                "outerWidth": width,
                "outerHeight": height,
                "scrollY": scroll_y,
                "theme": theme,
                "capture": {
                    "browserZoomPercent": zoom,
                    "shotSha256": f"{stem}-{scroll_y}",
                },
            }
        ),
        encoding="utf-8",
    )


class CollectionPipelineTest(unittest.TestCase):
    def test_geometry_rejects_dom_from_another_window(self):
        with self.assertRaisesRegex(ValueError, "窗口和 viewport 不匹配"):
            validate_capture_geometry(
                1920,
                1050,
                {
                    "dpr": 1.8,
                    "vw": 1920,
                    "vh": 535,
                    "outerWidth": 1920,
                    "outerHeight": 1050,
                    "capture": {"browserUiHeight": 87},
                },
                "mismatch.png",
            )

    def test_dom_double_read_detects_layout_change(self):
        before = {
            "url": "https://x.com/home",
            "hostname": "x.com",
            "scrollY": 10.0,
            "screenX": 0,
            "screenY": 0,
            "outerWidth": 100,
            "outerHeight": 120,
            "dpr": 2.0,
            "vw": 100,
            "vh": 80,
            "theme": "light",
            "cards": [
                {
                    "css": [10, -5, 90, 40],
                    "visibleCss": [10, 5, 90, 40],
                    "truncated": True,
                }
            ],
        }
        self.assertTrue(same(before, copy.deepcopy(before)))

        changed = copy.deepcopy(before)
        changed["cards"][0]["css"][2] += 1
        self.assertFalse(same(before, changed))

        changed = copy.deepcopy(before)
        changed["vh"] += 1
        self.assertFalse(same(before, changed))

    def test_run_js_unwraps_success_envelope(self):
        data = {
            "url": "https://x.com/home",
            "hostname": "x.com",
            "cards": [{"css": [0, 0, 10, 10]}],
        }
        with patch("feed_card_dataset.capture.subprocess.run") as run:
            run.return_value.stdout = json.dumps({"ok": True, "data": data})
            self.assertEqual(capture_module.run_js("x.com", 42), data)

    def test_run_js_raises_structured_page_extraction_error(self):
        error = {
            "code": "NO_VISIBLE_CARDS",
            "message": "选择器未匹配可见卡片",
            "url": "https://x.com/NASA/media",
            "readyState": "complete",
        }
        with (
            patch("feed_card_dataset.capture.subprocess.run") as run,
            self.assertRaises(capture_module.PageExtractionError) as raised,
        ):
            run.return_value.stdout = json.dumps({"ok": False, "error": error})
            capture_module.run_js("x.com", 42)

        rendered = str(raised.exception)
        self.assertEqual(raised.exception.code, "NO_VISIBLE_CARDS")
        self.assertEqual(raised.exception.details, error)
        for value in error.values():
            self.assertIn(value, rendered)

    def test_dom_extractor_contains_verified_new_site_selectors(self):
        for selector in (
            ".TopstoryItem:not(.TopstoryItem--advertCard):has(.ContentItem)",
            ".QuestionAnswer-content:has(.AnswerItem)",
            ".List-item:has(.AnswerItem)",
            'shreddit-post[id^="t3_"]',
            "shreddit-ad-post",
            'main [data-test^="product:"]',
        ):
            self.assertIn(selector, capture_module.JS)
        self.assertNotIn(".List-item .AnswerItem", capture_module.JS)
        self.assertNotIn(".QuestionAnswer-content .AnswerItem", capture_module.JS)
        self.assertNotIn("shreddit-comment", capture_module.JS)

    def test_yolo_conversion_clips_viewport_and_filters_tiny_card(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            shot = root / "sample.png"
            meta = root / "sample.json"
            label = root / "sample.txt"
            review = root / "review.png"
            Image.new("RGB", (200, 160), "white").save(shot)
            digest = hashlib.sha256(shot.read_bytes()).hexdigest()
            meta.write_text(
                json.dumps(
                    {
                        "dpr": 1,
                        "vw": 200,
                        "vh": 120,
                        "outerWidth": 200,
                        "outerHeight": 160,
                        "capture": {
                            "browserUiHeight": 40,
                            "shotSize": [200, 160],
                            "shotSha256": digest,
                        },
                        "cards": [
                            {
                                "css": [10, -10, 190, 50],
                                "visibleCss": [10, 5, 190, 50],
                                "truncated": True,
                            },
                            {
                                "css": [10, 119, 190, 120],
                                "visibleCss": [10, 119, 190, 120],
                                "truncated": False,
                            },
                        ],
                    }
                ),
                encoding="utf-8",
            )

            summary = convert(shot, meta, label, min_cards=1)
            self.assertEqual(summary["cards"], 1)
            self.assertEqual(summary["truncated"], 1)
            self.assertEqual(
                label.read_text(encoding="utf-8"),
                "0 0.500000 0.421875 0.900000 0.281250\n",
            )

            render_review(shot, summary["lines"], review)
            with Image.open(review) as review_image:
                self.assertEqual(review_image.size, (100, 80))

            with self.assertRaisesRegex(FileExistsError, "拒绝覆盖"):
                convert(shot, meta, label, min_cards=1)

    def test_batch_inputs_and_rejected_indices_are_safe(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            urls = root / "urls.txt"
            urls.write_text(
                "# feeds\nhttps://x.com/home\nhttps://weibo.com/\nhttps://www.zhihu.com/\nhttps://www.reddit.com/\nhttps://www.producthunt.com/\n",
                encoding="utf-8",
            )
            self.assertEqual(len(read_urls(urls)), 5)

            rejected = root / "rejected" / "x_demo_00003"
            rejected.mkdir(parents=True)
            (rejected / "x_demo_00003.json").write_text("{}", encoding="utf-8")
            (rejected / "producthunt_demo_00005.json").write_text("{}", encoding="utf-8")
            self.assertEqual(next_index(root, "demo"), 6)

            shots = root / "raw" / "shots"
            shots.mkdir(parents=True)
            (shots / "x_demo_00004.json").write_text(
                '{"capture":{"shotSha256":"abc"}}',
                encoding="utf-8",
            )
            self.assertEqual(existing_hashes(shots), {"abc"})

            urls.write_text(
                "https://x.com/home\nhttps://x.com/home\n",
                encoding="utf-8",
            )
            with self.assertRaisesRegex(ValueError, "重复 URL"):
                read_urls(urls)

            urls.write_text("https://news.reddit.com/\n", encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "不支持的 URL"):
                read_urls(urls)

    def test_detail_pages_force_one_card_when_list_min_is_higher(self):
        self.assertEqual(min_cards_for_url("https://x.com/berryxia/status/2082742319934210256", 3), 1)
        self.assertEqual(min_cards_for_url("https://twitter.com/OpenAI/status/1950240351547248941/photo/1", 3), 1)
        self.assertEqual(min_cards_for_url("https://weibo.com/1498396803/4893237464006724", 3), 1)
        self.assertEqual(min_cards_for_url("https://weibo.com/2803301701/Nsc1zFRfn", 3), 1)
        self.assertEqual(min_cards_for_url("https://www.zhihu.com/question/19550225", 3), 1)
        self.assertEqual(min_cards_for_url("https://www.zhihu.com/question/19550225/answer/1993418784334177262", 3), 1)
        self.assertEqual(min_cards_for_url("https://www.reddit.com/r/technology/comments/1uvirv6/example/", 3), 1)
        self.assertEqual(min_cards_for_url("https://x.com/home", 3), 3)
        self.assertEqual(min_cards_for_url("https://x.com/OpenAI", 3), 3)
        self.assertEqual(min_cards_for_url("https://x.com/OpenAI/status/not-a-number", 3), 3)
        self.assertEqual(min_cards_for_url("https://weibo.com/u/1498396803?tabtype=feed", 3), 3)
        self.assertEqual(min_cards_for_url("https://www.producthunt.com/topics/tech", 3), 3)

    def test_collector_default_allows_one_card_on_list_pages(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            urls = root / "urls.txt"
            urls.write_text("https://x.com/home\n", encoding="utf-8")

            def collect_one(_, stem, out_dir, *args):
                write_collected_sample(
                    out_dir,
                    stem,
                    url="https://x.com/home",
                )
                return True

            argv = [
                "feed-card-collect",
                "--urls",
                str(urls),
                "--out",
                str(root),
                "--batch",
                "demo",
                "--samples-per-url",
                "1",
            ]
            with (
                patch("feed_card_dataset.collector.sys.argv", argv),
                patch(
                    "feed_card_dataset.collector.front_window_id",
                    return_value=42,
                ),
                patch("feed_card_dataset.collector.navigate"),
                patch(
                    "feed_card_dataset.collector.active_url",
                    return_value="https://x.com/home",
                ),
                patch("feed_card_dataset.collector.scroll"),
                patch("feed_card_dataset.collector.collect_one", collect_one),
                patch(
                    "feed_card_dataset.collector.convert",
                    return_value={
                        "shot": "sample.png",
                        "cards": 1,
                        "truncated": 0,
                        "lines": [],
                    },
                ) as convert_sample,
                patch("feed_card_dataset.collector.render_review"),
                patch("feed_card_dataset.collector.time.sleep"),
                redirect_stdout(io.StringIO()),
                redirect_stderr(io.StringIO()),
            ):
                self.assertEqual(collector_main(), 0)

            self.assertEqual(convert_sample.call_args.kwargs["min_cards"], 1)

    def test_url_order_rotates_by_batch(self):
        urls = [f"https://x.com/source/{index}" for index in range(10)]
        first = order_urls(urls, 1, "first")
        self.assertEqual(first, order_urls(urls, 1, "first"))
        self.assertNotEqual(first, order_urls(urls, 1, "second"))
        self.assertEqual(set(first), set(urls))
        self.assertEqual(
            urls,
            [f"https://x.com/source/{index}" for index in range(10)],
        )

    def test_top_samples_are_about_ten_percent(self):
        self.assertEqual(
            [index for index in range(100) if is_top_sample(index)],
            list(range(0, 100, 10)),
        )

    def test_window_size_is_set_and_verified(self):
        with patch(
            "feed_card_dataset.collector.applescript",
            return_value="10|20|1738|1008",
        ) as run:
            self.assertEqual(set_window_size(42, 1728, 988), (10, 20, 1728, 988))
            self.assertEqual(run.call_args.args[-3:], ("42", "1728", "988"))

        with patch(
            "feed_card_dataset.collector.applescript",
            return_value="10|20|1700|1000",
        ) as run:
            with self.assertRaisesRegex(RuntimeError, "窗口 42.*实际边界为 10,20,1700,1000"):
                set_window_size(42, 1728, 988)
            self.assertEqual(run.call_count, 3)

        with patch(
            "feed_card_dataset.collector.applescript",
            return_value="-2560|-204|-640|846",
        ) as run:
            self.assertEqual(
                set_window_size(
                    42,
                    1920,
                    1050,
                    (-2560, -204, 2560, 1440),
                ),
                (-2560, -204, 1920, 1050),
            )
            self.assertEqual(
                run.call_args.args[-5:],
                ("42", "1920", "1050", "-2560", "-204"),
            )

    def test_window_size_clears_zoomed_state_and_retries_stale_bounds(self):
        with patch(
            "feed_card_dataset.collector.applescript",
            side_effect=(
                "-2560|-204|0|1206",
                "-2560|-204|-640|846",
            ),
        ) as run:
            self.assertEqual(
                set_window_size(
                    42,
                    1920,
                    1050,
                    (-2560, -234, 2560, 1440),
                ),
                (-2560, -204, 1920, 1050),
            )

        self.assertEqual(run.call_count, 2)
        self.assertIn(
            "set zoomed of targetWindow to false",
            run.call_args.args[0],
        )

    def test_display_selection_uses_main_or_only_secondary(self):
        displays = json.dumps(
            [
                {
                    "id": 1,
                    "main": True,
                    "x": 0,
                    "y": 0,
                    "width": 1728,
                    "height": 1117,
                },
                {
                    "id": 2,
                    "main": False,
                    "x": -2560,
                    "y": -204,
                    "width": 2560,
                    "height": 1440,
                },
            ]
        )
        with patch("feed_card_dataset.collector.subprocess.run") as run:
            run.return_value.stdout = displays
            self.assertEqual(display_bounds("main"), (0, 0, 1728, 1117))
            self.assertEqual(
                display_bounds("secondary"),
                (-2560, -204, 2560, 1440),
            )

        with patch("feed_card_dataset.collector.subprocess.run") as run:
            run.return_value.stdout = json.dumps([json.loads(displays)[0]])
            with self.assertRaisesRegex(RuntimeError, "没有检测到副屏"):
                display_bounds("secondary")

    def test_collection_lock_covers_dataset_and_browser_window(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            first = acquire_collection_locks(root / "first", 42)
            try:
                with self.assertRaises(LockUnavailableError):
                    acquire_collection_locks(root / "first", 43)
                with self.assertRaises(LockUnavailableError):
                    acquire_collection_locks(root / "second", 42)
            finally:
                release_locks(first)

            second = acquire_collection_locks(root / "second", 42)
            release_locks(second)

    def test_debug_commands_lock_standard_dataset_paths(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory) / "dataset"
            (root / "raw" / "shots").mkdir(parents=True)
            alias = Path(directory) / "dataset-alias"
            alias.symlink_to(root, target_is_directory=True)
            handles = acquire_dataset_lock(root)
            try:
                with (
                    patch(
                        "sys.argv",
                        [
                            "feed-card-capture",
                            "42",
                            "sample",
                            str(root / "raw" / "shots"),
                            "--expect-host",
                            "x.com",
                        ],
                    ),
                    patch(
                        "feed_card_dataset.capture.collect_one"
                    ) as collect_one,
                    self.assertRaises(LockUnavailableError),
                ):
                    capture_main()
                collect_one.assert_not_called()

                with (
                    patch(
                        "sys.argv",
                        [
                            "feed-card-label",
                            str(root / "raw" / "shots" / "sample.png"),
                            str(root / "raw" / "shots" / "sample.json"),
                            str(root / "raw" / "labels" / "sample.txt"),
                        ],
                    ),
                    patch(
                        "feed_card_dataset.yolo_labels.convert"
                    ) as convert_sample,
                    self.assertRaises(LockUnavailableError),
                ):
                    label_main()
                convert_sample.assert_not_called()

                with (
                    patch(
                        "sys.argv",
                        [
                            "feed-card-capture",
                            "42",
                            "sample",
                            str(alias / "raw" / "shots"),
                            "--expect-host",
                            "x.com",
                        ],
                    ),
                    patch(
                        "feed_card_dataset.capture.collect_one"
                    ) as collect_alias,
                    self.assertRaises(LockUnavailableError),
                ):
                    capture_main()
                collect_alias.assert_not_called()

                with (
                    patch(
                        "sys.argv",
                        [
                            "feed-card-capture",
                            "42",
                            "sample",
                            str(root / "RAW" / "SHOTS"),
                            "--expect-host",
                            "x.com",
                        ],
                    ),
                    patch(
                        "feed_card_dataset.capture.collect_one"
                    ) as collect_case_alias,
                    self.assertRaises(LockUnavailableError),
                ):
                    capture_main()
                collect_case_alias.assert_not_called()
            finally:
                release_locks(handles)

    def test_window_setup_failure_releases_collection_locks(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory) / "dataset"
            urls = Path(directory) / "urls.txt"
            urls.write_text("https://x.com/home\n", encoding="utf-8")
            argv = [
                "feed-card-collect",
                "--urls",
                str(urls),
                "--out",
                str(root),
                "--batch",
                "demo",
                "--browser-window-id",
                "42",
                "--window-width",
                "1512",
                "--window-height",
                "855",
            ]
            errors = []
            with (
                patch("feed_card_dataset.collector.sys.argv", argv),
                patch(
                    "feed_card_dataset.collector.set_window_size",
                    side_effect=RuntimeError("window setup failed"),
                ),
            ):
                try:
                    collector_main()
                except RuntimeError as error:
                    errors.append(error)

            self.assertEqual(len(errors), 1)
            self.assertEqual(str(errors[0]), "window setup failed")
            handles = acquire_collection_locks(root, 42)
            release_locks(handles)

    def test_collector_rejects_non_positive_browser_window_id(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            urls = root / "urls.txt"
            urls.write_text("https://x.com/home\n", encoding="utf-8")
            argv = [
                "feed-card-collect",
                "--urls",
                str(urls),
                "--out",
                str(root / "dataset"),
                "--batch",
                "demo",
                "--browser-window-id",
                "0",
            ]
            with (
                patch("feed_card_dataset.collector.sys.argv", argv),
                patch(
                    "feed_card_dataset.collector.front_window_id",
                    side_effect=AssertionError("不应回退到默认窗口"),
                ) as select_window,
                redirect_stderr(io.StringIO()),
                self.assertRaises(SystemExit) as raised,
            ):
                collector_main()

        self.assertEqual(raised.exception.code, 2)
        select_window.assert_not_called()

    def test_expected_environment_checks_height(self):
        meta = {
            "outerWidth": 1728,
            "outerHeight": 987,
            "theme": "light",
            "capture": {"browserZoomPercent": 90},
        }
        args = Namespace(
            expect_width=1728,
            expect_height=988,
            expect_zoom=90,
            expect_theme="light",
        )
        with self.assertRaisesRegex(EnvironmentMismatchError, "height=987"):
            check_expected(meta, args)

    def test_second_consecutive_theme_mismatch_stops_batch(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            urls = root / "urls.txt"
            urls.write_text("https://x.com/home\n", encoding="utf-8")
            themes = iter(("dark", "light", "dark", "dark", "light"))
            attempts = 0

            def collect_one(_, stem, out_dir, *args):
                nonlocal attempts
                attempts += 1
                write_collected_sample(
                    out_dir,
                    stem,
                    url="https://x.com/home",
                    theme=next(themes),
                    scroll_y=attempts,
                )
                return True

            argv = [
                "feed-card-collect",
                "--urls",
                str(urls),
                "--out",
                str(root),
                "--batch",
                "demo",
                "--samples-per-url",
                "5",
                "--expect-theme",
                "light",
            ]
            with (
                patch("feed_card_dataset.collector.sys.argv", argv),
                patch(
                    "feed_card_dataset.collector.front_window_id",
                    return_value=42,
                ),
                patch("feed_card_dataset.collector.navigate"),
                patch(
                    "feed_card_dataset.collector.active_url",
                    return_value="https://x.com/home",
                ),
                patch("feed_card_dataset.collector.scroll"),
                patch("feed_card_dataset.collector.collect_one", collect_one),
                patch(
                    "feed_card_dataset.collector.convert",
                    return_value={
                        "shot": "sample.png",
                        "cards": 1,
                        "truncated": 0,
                        "lines": [],
                    },
                ) as convert_sample,
                patch("feed_card_dataset.collector.render_review"),
                patch("feed_card_dataset.collector.time.sleep"),
                redirect_stdout(io.StringIO()),
                redirect_stderr(io.StringIO()),
            ):
                self.assertEqual(collector_main(), 1)

            self.assertEqual(attempts, 4)
            self.assertEqual(convert_sample.call_count, 1)
            self.assertTrue((root / "rejected" / "x_demo_00001").is_dir())
            self.assertTrue((root / "rejected" / "x_demo_00003").is_dir())
            self.assertTrue((root / "rejected" / "x_demo_00004").is_dir())
            self.assertFalse((root / "rejected" / "x_demo_00005").exists())
            self.assertTrue((root / DATASET_MARKER).is_file())
            handles = acquire_collection_locks(root, 42)
            release_locks(handles)

    def test_size_and_zoom_mismatches_stop_batch_immediately(self):
        cases = (
            {"width": 1511},
            {"height": 854},
            {"zoom": 90},
        )
        for actual in cases:
            with self.subTest(actual=actual), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                urls = root / "urls.txt"
                urls.write_text("https://x.com/home\n", encoding="utf-8")
                attempts = 0

                def collect_one(_, stem, out_dir, *args):
                    nonlocal attempts
                    attempts += 1
                    write_collected_sample(
                        out_dir,
                        stem,
                        url="https://x.com/home",
                        **actual,
                    )
                    return True

                argv = [
                    "feed-card-collect",
                    "--urls",
                    str(urls),
                    "--out",
                    str(root),
                    "--batch",
                    "demo",
                    "--samples-per-url",
                    "3",
                    "--expect-width",
                    "1512",
                    "--expect-height",
                    "855",
                    "--expect-zoom",
                    "100",
                ]
                with (
                    patch("feed_card_dataset.collector.sys.argv", argv),
                    patch(
                        "feed_card_dataset.collector.front_window_id",
                        return_value=42,
                    ),
                    patch("feed_card_dataset.collector.navigate"),
                    patch(
                        "feed_card_dataset.collector.active_url",
                        return_value="https://x.com/home",
                    ),
                    patch("feed_card_dataset.collector.scroll"),
                    patch(
                        "feed_card_dataset.collector.collect_one",
                        collect_one,
                    ),
                    patch("feed_card_dataset.collector.convert") as convert_sample,
                    patch("feed_card_dataset.collector.time.sleep"),
                    redirect_stdout(io.StringIO()),
                    redirect_stderr(io.StringIO()),
                ):
                    self.assertEqual(collector_main(), 1)

                self.assertEqual(attempts, 1)
                convert_sample.assert_not_called()

    def test_page_extraction_failure_skips_remaining_samples_for_url(self):
        error = {
            "code": "NO_VISIBLE_CARDS",
            "message": "选择器未匹配可见卡片",
            "url": "https://x.com/NASA/media",
            "readyState": "complete",
        }
        extraction_error = None
        with patch("feed_card_dataset.capture.subprocess.run") as run:
            run.return_value.stdout = json.dumps({"ok": False, "error": error})
            try:
                capture_module.run_js("x.com", 42)
            except capture_module.PageExtractionError as raised:
                extraction_error = raised
            else:
                self.fail("run_js 没有抛出 PageExtractionError")
        self.assertIsNotNone(extraction_error)

        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            urls = root / "urls.txt"
            failing_url = "https://x.com/NASA/media"
            working_url = "https://x.com/home"
            urls.write_text(
                f"{failing_url}\n{working_url}\n",
                encoding="utf-8",
            )
            current_url = ""
            attempts = Counter()

            def navigate(_, url):
                nonlocal current_url
                current_url = url

            def collect_one(_, stem, out_dir, *args):
                attempts[current_url] += 1
                if current_url == failing_url:
                    raise extraction_error
                write_collected_sample(
                    out_dir,
                    stem,
                    url=current_url,
                    scroll_y=attempts[current_url],
                )
                return True

            argv = [
                "feed-card-collect",
                "--urls",
                str(urls),
                "--out",
                str(root),
                "--batch",
                "demo",
                "--samples-per-url",
                "3",
                "--retries",
                "3",
            ]
            with (
                patch("feed_card_dataset.collector.sys.argv", argv),
                patch(
                    "feed_card_dataset.collector.front_window_id",
                    return_value=42,
                ),
                patch(
                    "feed_card_dataset.collector.navigate",
                    navigate,
                ),
                patch(
                    "feed_card_dataset.collector.active_url",
                    side_effect=lambda _: current_url,
                ),
                patch("feed_card_dataset.collector.scroll"),
                patch("feed_card_dataset.collector.collect_one", collect_one),
                patch(
                    "feed_card_dataset.collector.convert",
                    return_value={
                        "shot": "sample.png",
                        "cards": 1,
                        "truncated": 0,
                        "lines": [],
                    },
                ),
                patch("feed_card_dataset.collector.render_review"),
                patch("feed_card_dataset.collector.time.sleep"),
                redirect_stdout(io.StringIO()),
                redirect_stderr(io.StringIO()),
            ):
                self.assertEqual(collector_main(), 1)

            self.assertEqual(attempts[failing_url], 3)
            self.assertEqual(attempts[working_url], 3)

    def test_unexpected_extractor_error_stops_batch(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            urls = root / "urls.txt"
            urls.write_text("https://x.com/home\nhttps://x.com/OpenAI\n", encoding="utf-8")
            current_url = ""
            attempts = Counter()

            def navigate(_, url):
                nonlocal current_url
                current_url = url

            def collect_one(*_):
                attempts[current_url] += 1
                raise capture_module.PageExtractionError({"code": "JAVASCRIPT_ERROR", "message": "selector bug"})

            argv = ["feed-card-collect", "--urls", str(urls), "--out", str(root), "--batch", "demo", "--samples-per-url", "3", "--retries", "2"]
            with (
                patch("feed_card_dataset.collector.sys.argv", argv),
                patch("feed_card_dataset.collector.front_window_id", return_value=42),
                patch("feed_card_dataset.collector.navigate", navigate),
                patch("feed_card_dataset.collector.active_url", side_effect=lambda _: current_url),
                patch("feed_card_dataset.collector.scroll"),
                patch("feed_card_dataset.collector.collect_one", collect_one),
                patch("feed_card_dataset.collector.time.sleep"),
                redirect_stdout(io.StringIO()),
                redirect_stderr(io.StringIO()),
            ):
                self.assertEqual(collector_main(), 1)

            self.assertEqual(sum(attempts.values()), 2)
            self.assertEqual(len(attempts), 1)

    def test_rejected_top_sample_scrolls_before_next_attempt(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            urls = root / "urls.txt"
            urls.write_text("https://x.com/home\n", encoding="utf-8")
            attempts = 0

            def collect_one(_, stem, out_dir, *args):
                nonlocal attempts
                attempts += 1
                out_dir.mkdir(parents=True, exist_ok=True)
                (out_dir / f"{stem}.png").write_bytes(b"png")
                (out_dir / f"{stem}.json").write_text(
                    json.dumps(
                        {
                            "url": "https://x.com/home",
                            "outerWidth": 1728,
                            "outerHeight": 988,
                            "scrollY": 0 if attempts == 1 else 500,
                            "theme": "light",
                            "capture": {
                                "browserZoomPercent": 100,
                                "shotSha256": f"shot-{attempts}",
                            },
                        }
                    ),
                    encoding="utf-8",
                )
                return True

            def convert_sample(shot, *args, **kwargs):
                if shot.stem.endswith("00001"):
                    raise ValueError("有效卡片数 1 不在 3–15 范围内")
                return {
                    "shot": shot.name,
                    "cards": 3,
                    "truncated": 0,
                    "lines": [],
                }

            argv = [
                "feed-card-collect",
                "--urls",
                str(urls),
                "--out",
                str(root),
                "--batch",
                "demo",
                "--samples-per-url",
                "2",
                "--scroll-min",
                "500",
                "--scroll-max",
                "500",
            ]
            with (
                patch("feed_card_dataset.collector.sys.argv", argv),
                patch(
                    "feed_card_dataset.collector.front_window_id",
                    return_value=42,
                ),
                patch("feed_card_dataset.collector.navigate"),
                patch(
                    "feed_card_dataset.collector.active_url",
                    return_value="https://x.com/home",
                ),
                patch("feed_card_dataset.collector.scroll") as scroll,
                patch("feed_card_dataset.collector.collect_one", collect_one),
                patch(
                    "feed_card_dataset.collector.convert",
                    convert_sample,
                ),
                patch("feed_card_dataset.collector.render_review"),
                patch("feed_card_dataset.collector.time.sleep"),
                redirect_stderr(io.StringIO()),
            ):
                self.assertEqual(collector_main(), 1)

            self.assertEqual(
                [item.args[1] for item in scroll.call_args_list],
                [-10_000_000, 500],
            )

    def test_site_target_reports_missing_samples(self):
        self.assertEqual(
            site_target_status(
                {"x", "weibo"},
                Counter({"x": 8, "weibo": 6}),
                8,
            ),
            [
                {"site": "weibo", "target": 8, "succeeded": 6, "missing": 2},
                {"site": "x", "target": 8, "succeeded": 8, "missing": 0},
            ],
        )

    def test_batch_target_counts_only_complete_existing_samples(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            shots = root / "raw" / "shots"
            labels = root / "raw" / "labels"
            reviews = root / "review"
            for path in (shots, labels, reviews):
                path.mkdir(parents=True)

            def write_valid(stem: str, color: str, theme: str) -> None:
                shot = shots / f"{stem}.png"
                Image.new("RGB", (10, 8), color).save(shot)
                digest = hashlib.sha256(shot.read_bytes()).hexdigest()
                (shots / f"{stem}.json").write_text(
                    json.dumps(
                        {
                            "outerWidth": 1512,
                            "outerHeight": 855,
                            "theme": theme,
                            "capture": {
                                "shotSha256": digest,
                                "shotSize": [10, 8],
                                "browserZoomPercent": 100,
                            },
                        }
                    ),
                    encoding="utf-8",
                )
                (labels / f"{stem}.txt").write_text(
                    "0 0.500000 0.500000 0.400000 0.400000\n",
                    encoding="utf-8",
                )
                Image.new("RGB", (5, 4), color).save(
                    reviews / f"{stem}.png"
                )

            write_valid("x_demo_00001", "white", "light")
            corrupt = "x_demo_00002"
            (shots / f"{corrupt}.png").write_bytes(b"not-png")
            (shots / f"{corrupt}.json").write_text("{}", encoding="utf-8")
            (labels / f"{corrupt}.txt").write_text("bad", encoding="utf-8")
            (reviews / f"{corrupt}.png").write_bytes(b"not-png")
            write_valid("weibo_demo_00003", "black", "dark")
            write_valid("zhihu_demo_00004", "red", "light")

            self.assertEqual(
                existing_batch_successes(
                    shots,
                    labels,
                    reviews,
                    "demo",
                    expect_width=1512,
                    expect_height=855,
                    expect_zoom=100,
                    expect_theme="light",
                ),
                Counter({"x": 1, "zhihu": 1}),
            )


if __name__ == "__main__":
    unittest.main()
