import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from feed_card_dataset.dataset_deleter import delete_dataset
from feed_card_dataset.dataset_integrity import ensure_dataset_marker
from feed_card_dataset.dataset_lock import (
    LockUnavailableError,
    acquire_dataset_lock,
    release_locks,
)


def create_dataset(root: Path) -> Path:
    shot = root / "raw" / "shots" / "sample.png"
    shot.parent.mkdir(parents=True)
    shot.write_bytes(b"sample")
    ensure_dataset_marker(root)
    return shot


class DatasetDeleterTest(unittest.TestCase):
    def test_preview_does_not_delete_dataset(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory) / "dataset"
            shot = create_dataset(root)

            report = delete_dataset(root)

            self.assertEqual(report["status"], "planned")
            self.assertTrue(shot.is_file())

    def test_confirmed_delete_removes_dataset_directory(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory) / "dataset"
            create_dataset(root)

            report = delete_dataset(root, confirmed=True)

            self.assertEqual(report["status"], "deleted")
            self.assertFalse(root.exists())

    def test_delete_refuses_unrecognized_or_protected_directory(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory) / "not-a-dataset"
            (root / "raw").mkdir(parents=True)
            (root / "important.txt").write_text("keep", encoding="utf-8")
            ensure_dataset_marker(root)
            with self.assertRaisesRegex(ValueError, "未受管内容"):
                delete_dataset(root, confirmed=True)

            unmarked = Path(directory) / "unmarked"
            (unmarked / "raw").mkdir(parents=True)
            with self.assertRaisesRegex(ValueError, "数据集标识"):
                delete_dataset(unmarked, confirmed=True)

        with self.assertRaisesRegex(ValueError, "受保护目录"):
            delete_dataset(Path.cwd(), confirmed=True)
        with self.assertRaisesRegex(ValueError, "受保护目录"):
            delete_dataset(Path.cwd().parent, confirmed=True)

    def test_legacy_dataset_lock_is_accepted_with_managed_contents(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory) / "dataset"
            (root / "raw").mkdir(parents=True)
            (root / ".feed-card-dataset.lock").write_text(
                "",
                encoding="utf-8",
            )

            report = delete_dataset(root)

            self.assertEqual(report["status"], "planned")

    def test_active_dataset_lock_blocks_delete(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory) / "dataset"
            create_dataset(root)
            handles = acquire_dataset_lock(root)
            try:
                with self.assertRaisesRegex(
                    LockUnavailableError,
                    rf"pid={os.getpid()} command=",
                ):
                    delete_dataset(root, confirmed=True)
            finally:
                release_locks(handles)

    def test_dataset_lock_remains_active_after_directory_rename(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory) / "dataset"
            staging = Path(directory) / ".dataset.deleting"
            (root / "raw").mkdir(parents=True)
            handles = acquire_dataset_lock(root)
            try:
                root.rename(staging)
                with self.assertRaises(LockUnavailableError):
                    acquire_dataset_lock(root)
                staging.rename(root)
            finally:
                release_locks(handles)

    def test_dataset_lock_normalizes_case_aliases(self):
        with tempfile.TemporaryDirectory() as directory:
            first = Path(directory) / "DataSet"
            second = Path(directory) / "dataset"
            handles = acquire_dataset_lock(first)
            try:
                with self.assertRaises(LockUnavailableError):
                    acquire_dataset_lock(second)
            finally:
                release_locks(handles)

    def test_partial_delete_reports_data_loss_and_restores_path(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory) / "dataset"
            shot = create_dataset(root)

            def fail_after_one_file(staging):
                (
                    staging / "raw" / "shots" / "sample.png"
                ).unlink()
                raise OSError("simulated failure")

            with (
                patch(
                    "feed_card_dataset.dataset_deleter.shutil.rmtree",
                    side_effect=fail_after_one_file,
                ),
                self.assertRaisesRegex(
                    RuntimeError,
                    "部分文件可能已删除",
                ),
            ):
                delete_dataset(root, confirmed=True)

            self.assertTrue(root.is_dir())
            self.assertFalse(shot.exists())


if __name__ == "__main__":
    unittest.main()
