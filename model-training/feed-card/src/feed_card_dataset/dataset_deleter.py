#!/usr/bin/env python3
"""
Preview or permanently delete one dataset directory.
"""

import argparse
import json
import os
import shutil
import sys
from pathlib import Path

from .dataset_integrity import DATASET_MARKER, validate_dataset_marker
from .dataset_lock import LockUnavailableError, acquire_dataset_lock, release_locks, validate_dataset_paths


def validate_delete_target(root: Path) -> Path:
    """
    确认目标是受管数据集且不覆盖系统、主目录或当前工作目录边界。
    """

    if root.is_symlink() or not root.is_dir():
        raise ValueError(f"数据集目录不存在或不是普通目录: {root}")
    resolved = root.resolve(strict=True)
    home = Path.home().resolve()
    current = Path.cwd().resolve()
    # 同时保护目录本身及其祖先，防止一次递归删除带走主目录或当前工作树。
    if resolved == Path(resolved.anchor) or home == resolved or home.is_relative_to(resolved) or current == resolved or current.is_relative_to(resolved):
        raise ValueError(f"拒绝删除受保护目录: {resolved}")
    validate_dataset_paths(resolved)
    # 根目录白名单限制 rmtree 的职责范围；样本文件只能位于这些受管子目录中。
    allowed = {DATASET_MARKER, ".feed-card-dataset.lock", "quarantine", "raw", "review", "rejected"}
    unexpected = sorted(path.name for path in resolved.iterdir() if path.name not in allowed and not path.name.startswith("smoke-"))
    if unexpected:
        raise ValueError("数据集根目录包含未受管内容: " + ", ".join(unexpected))
    marker = resolved / DATASET_MARKER
    if marker.exists() or marker.is_symlink():
        validate_dataset_marker(resolved)
    else:
        # 旧数据集没有 JSON 身份文件，只兼容普通文件形式的历史锁标识。
        legacy_marker = resolved / ".feed-card-dataset.lock"
        if legacy_marker.is_symlink() or not legacy_marker.is_file():
            raise ValueError(f"缺少有效的数据集标识文件: {marker}")
    return resolved


def delete_dataset(root: Path, *, confirmed: bool = False) -> dict:
    """
    预览删除目标，或在外部路径锁保护下永久删除整个数据集目录。
    """

    root = validate_delete_target(root)
    if not confirmed:
        return {"status": "planned", "root": str(root), "message": "增加 --yes 后永久删除该目录"}

    # 锁文件位于数据集外部并由原绝对路径派生，根目录改名后锁仍保持同一路径互斥。
    lock_handles = acquire_dataset_lock(root)
    staging = root.with_name(f".{root.name}.deleting-{os.getpid()}")
    try:
        # 首次校验与取得锁之间目录可能变化，因此在锁内再次确认身份和内容边界。
        validate_delete_target(root)
        if staging.exists() or staging.is_symlink():
            raise FileExistsError(f"删除临时目录已存在: {staging}")
        # 先改为同级临时名称，使原路径立即消失，再递归删除已经锁定的目录树。
        root.rename(staging)
        try:
            shutil.rmtree(staging)
        except BaseException as error:
            # rmtree 不是事务；回滚只能恢复尚存文件的路径，不能找回已经删除的内容。
            remaining = staging
            if staging.exists() and not root.exists():
                try:
                    staging.rename(root)
                    remaining = root
                except OSError as rollback_error:
                    raise RuntimeError("删除中断，部分文件可能已删除；" f"剩余数据位于: {staging}") from rollback_error
            raise RuntimeError("删除中断，部分文件可能已删除；" f"剩余数据位于: {remaining}") from error
    finally:
        release_locks(lock_handles)
    return {"status": "deleted", "root": str(root)}


def main() -> int:
    """
    解析 feed-card-delete 参数；未确认时只输出计划，确认后才执行删除。
    """

    parser = argparse.ArgumentParser(description="预览或永久删除整个数据集目录")
    parser.add_argument("--out", type=Path, default=Path("feed_dataset"))
    parser.add_argument("--yes", action="store_true", help="确认永久删除数据集目录及其全部内容")
    args = parser.parse_args()
    try:
        report = delete_dataset(args.out, confirmed=args.yes)
    except (LockUnavailableError, OSError, RuntimeError, ValueError) as error:
        print(json.dumps({"status": "error", "root": str(args.out), "error": str(error)}, ensure_ascii=False), file=sys.stderr)
        return 2
    print(json.dumps(report, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
