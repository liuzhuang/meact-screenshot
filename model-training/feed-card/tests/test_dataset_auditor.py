import hashlib
import io
import json
import tempfile
import unittest
from contextlib import redirect_stderr
from pathlib import Path
from unittest.mock import patch

from PIL import Image

from feed_card_dataset.collector import reject
from feed_card_dataset.dataset_auditor import audit_dataset, scan_dataset
from feed_card_dataset.dataset_lock import (
    LockUnavailableError,
    acquire_dataset_lock,
    release_locks,
)


def write_sample(
    root: Path,
    stem: str,
    *,
    shot_bytes: bytes | None = None,
    label: str = "0 0.500000 0.500000 0.400000 0.400000\n",
    shot_hash: str | None = None,
) -> bytes:
    shots = root / "raw" / "shots"
    labels = root / "raw" / "labels"
    reviews = root / "review"
    for path in (shots, labels, reviews):
        path.mkdir(parents=True, exist_ok=True)
    shot = shots / f"{stem}.png"
    if shot_bytes is None:
        Image.new("RGB", (10, 8), "white").save(shot)
        shot_bytes = shot.read_bytes()
    else:
        shot.write_bytes(shot_bytes)
    digest = hashlib.sha256(shot_bytes).hexdigest()
    (shots / f"{stem}.json").write_text(
        json.dumps(
            {
                "capture": {
                    "shotSha256": shot_hash or digest,
                    "shotSize": [10, 8],
                }
            }
        ),
        encoding="utf-8",
    )
    (labels / f"{stem}.txt").write_text(label, encoding="utf-8")
    Image.new("RGB", (5, 4), "white").save(reviews / f"{stem}.png")
    return shot_bytes


class DatasetAuditorTest(unittest.TestCase):
    def test_active_dataset_lock_blocks_scan_and_apply(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            handles = acquire_dataset_lock(root)
            try:
                with self.assertRaises(LockUnavailableError):
                    audit_dataset(root, apply=True)
            finally:
                release_locks(handles)

    def test_dry_run_then_apply_quarantines_safe_findings(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            first = "x_demo_00001"
            duplicate = "x_demo_00002"
            incomplete = "weibo_demo_00003"
            invalid = "weibo_demo_00004"
            shot_bytes = write_sample(root, first)
            write_sample(root, duplicate, shot_bytes=shot_bytes)
            (root / "raw" / "shots" / f"{incomplete}.png").write_bytes(
                shot_bytes
            )
            write_sample(root, invalid, shot_hash="wrong")

            report, returncode = audit_dataset(root)
            self.assertEqual(returncode, 1)
            self.assertEqual(report["moved"], 0)
            self.assertEqual(
                {finding["reason"] for finding in report["findings"]},
                {"duplicate", "incomplete", "invalid"},
            )
            self.assertTrue(
                (root / "raw" / "shots" / f"{duplicate}.png").is_file()
            )

            with redirect_stderr(io.StringIO()):
                report, returncode = audit_dataset(root, apply=True)
            self.assertEqual(returncode, 0)
            self.assertEqual(report["moved"], 3)
            self.assertEqual(report["remaining"], 0)
            for stem in (duplicate, incomplete, invalid):
                destination = root / "rejected" / stem
                self.assertTrue(destination.is_dir())
                self.assertTrue((destination / "cleanup.json").is_file())
                self.assertTrue(
                    (destination / "raw" / "shots" / f"{stem}.png").is_file()
                )
            with Image.open(
                root
                / "rejected"
                / duplicate
                / "raw"
                / "shots"
                / f"{duplicate}.png"
            ) as shot:
                self.assertEqual(shot.size, (10, 8))
            with Image.open(
                root
                / "rejected"
                / duplicate
                / "review"
                / f"{duplicate}.png"
            ) as review:
                self.assertEqual(review.size, (5, 4))
            findings, _ = scan_dataset(root)
            self.assertEqual(findings, [])

    def test_duplicate_with_different_labels_requires_manual_choice(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            first = "x_demo_00001"
            second = "x_demo_00002"
            shot_bytes = write_sample(root, first)
            write_sample(
                root,
                second,
                shot_bytes=shot_bytes,
                label="0 0.500000 0.500000 0.200000 0.200000\n",
            )

            report, returncode = audit_dataset(root, apply=True)

            self.assertEqual(returncode, 1)
            self.assertEqual(report["moved"], 0)
            self.assertEqual(report["findings"][0]["reason"], "duplicate_conflict")
            self.assertTrue(
                (root / "raw" / "shots" / f"{first}.png").is_file()
            )
            self.assertTrue(
                (root / "raw" / "shots" / f"{second}.png").is_file()
            )

    def test_active_collection_lock_blocks_apply(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            shots = root / "raw" / "shots"
            shots.mkdir(parents=True)
            stem = "x_demo_00001"
            Image.new("RGB", (10, 8), "white").save(shots / f"{stem}.png")
            (shots / f".{stem}.lock").write_text("", encoding="utf-8")

            report, returncode = audit_dataset(root, apply=True)

            self.assertEqual(returncode, 1)
            self.assertEqual(report["moved"], 0)
            self.assertIn(
                "active_lock",
                {finding["reason"] for finding in report["findings"]},
            )
            self.assertTrue((shots / f"{stem}.png").is_file())

    def test_rejected_symlink_blocks_apply(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory) / "dataset"
            outside = Path(directory) / "outside"
            shots = root / "raw" / "shots"
            shots.mkdir(parents=True)
            outside.mkdir()
            stem = "x_demo_00001"
            Image.new("RGB", (10, 8), "white").save(shots / f"{stem}.png")
            (root / "rejected").symlink_to(outside, target_is_directory=True)

            report, returncode = audit_dataset(root, apply=True)

            self.assertEqual(returncode, 1)
            self.assertEqual(report["moved"], 0)
            self.assertIn(
                "unsafe_path",
                {finding["reason"] for finding in report["findings"]},
            )
            self.assertEqual(list(outside.iterdir()), [])
            self.assertTrue((shots / f"{stem}.png").is_file())

    def test_raw_parent_symlink_is_never_traversed(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory) / "dataset"
            outside = Path(directory) / "outside"
            outside_shots = outside / "shots"
            outside_shots.mkdir(parents=True)
            root.mkdir()
            (root / "raw").symlink_to(outside, target_is_directory=True)
            stem = "x_demo_00001"
            Image.new("RGB", (10, 8), "white").save(
                outside_shots / f"{stem}.png"
            )

            report, returncode = audit_dataset(root, apply=True)

            self.assertEqual(returncode, 1)
            self.assertEqual(report["moved"], 0)
            self.assertIn(
                "unsafe_path",
                {finding["reason"] for finding in report["findings"]},
            )
            self.assertTrue((outside_shots / f"{stem}.png").is_file())

    def test_interrupted_quarantine_resumes_from_staging_directory(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            stem = "x_demo_00001"
            shot = root / "raw" / "shots" / f"{stem}.png"
            meta = root / "raw" / "shots" / f"{stem}.json"
            shot.parent.mkdir(parents=True)
            shot.write_bytes(b"shot")
            meta.write_text("{}", encoding="utf-8")
            original_replace = Path.replace

            def fail_on_meta(path, target):
                if path == meta:
                    raise OSError("simulated interruption")
                return original_replace(path, target)

            with (
                patch.object(Path, "replace", fail_on_meta),
                redirect_stderr(io.StringIO()),
                self.assertRaisesRegex(OSError, "simulated interruption"),
            ):
                reject(root, stem, shot, meta)

            staging = root / "rejected" / f".{stem}.moving"
            self.assertTrue(
                (staging / "raw" / "shots" / f"{stem}.png").is_file()
            )
            self.assertTrue(meta.is_file())

            with redirect_stderr(io.StringIO()):
                reject(root, stem, shot, meta)

            destination = root / "rejected" / stem / "raw" / "shots"
            self.assertFalse(staging.exists())
            self.assertEqual((destination / f"{stem}.png").read_bytes(), b"shot")
            self.assertEqual(
                (destination / f"{stem}.json").read_text(encoding="utf-8"),
                "{}",
            )

    def test_auditor_finishes_interrupted_staging_rename(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            stem = "x_demo_00001"
            shot = root / "raw" / "shots" / f"{stem}.png"
            shot.parent.mkdir(parents=True)
            shot.write_bytes(b"shot")

            with (
                patch.object(Path, "rename", side_effect=OSError("interrupted")),
                redirect_stderr(io.StringIO()),
                self.assertRaisesRegex(OSError, "interrupted"),
            ):
                audit_dataset(root, apply=True)

            self.assertFalse(shot.exists())
            staging = root / "rejected" / f".{stem}.moving"
            staged_manifest = json.loads(
                (staging / "cleanup.json").read_text(encoding="utf-8")
            )
            self.assertEqual(staged_manifest["reason"], "incomplete")
            report, returncode = audit_dataset(root)
            self.assertEqual(returncode, 1)
            self.assertEqual(
                report["findings"][0]["reason"],
                "interrupted_quarantine",
            )

            with redirect_stderr(io.StringIO()):
                report, returncode = audit_dataset(root, apply=True)

            self.assertEqual(returncode, 0)
            self.assertEqual(report["moved"], 1)
            destination = root / "rejected" / stem
            self.assertTrue(
                (destination / "raw" / "shots" / f"{stem}.png").is_file()
            )
            final_manifest = json.loads(
                (destination / "cleanup.json").read_text(encoding="utf-8")
            )
            self.assertEqual(final_manifest["reason"], "incomplete")


if __name__ == "__main__":
    unittest.main()
