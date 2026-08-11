"""
Cross-process locks for dataset and Chrome-window mutations.
"""

import fcntl
import hashlib
import os
import sys
import tempfile
import unicodedata
from pathlib import Path
from typing import IO


# 锁竞争使用独立异常，命令入口据此区分「已有任务」与普通文件操作失败。
class LockUnavailableError(RuntimeError):
    """
    Another process already owns a required lock.
    """


def validate_dataset_paths(root: Path) -> None:
    """
    拒绝根目录及固定受管子目录上的符号链接和非目录节点。
    """

    if root.is_symlink() or (root.exists() and not root.is_dir()):
        raise ValueError("数据集根目录必须是普通目录")
    # 这里只验证采集、审核和隔离会访问的目录，不创建目录也不扫描其中内容。
    for relative in (Path("raw"), Path("raw/shots"), Path("raw/labels"), Path("review"), Path("rejected")):
        current = root
        for part in relative.parts:
            current /= part
            if current.is_symlink() or (current.exists() and not current.is_dir()):
                raise ValueError(f"数据集受管路径必须是普通目录: {current}")


def _acquire(path: Path) -> IO[str]:
    """
    非阻塞取得排他 flock；返回的打开文件句柄决定锁的生命周期。
    """

    path.parent.mkdir(parents=True, exist_ok=True)
    flags = os.O_CREAT | os.O_RDWR
    # 支持 O_NOFOLLOW 的系统上拒绝把锁文件打开到符号链接目标。
    if hasattr(os, "O_NOFOLLOW"):
        flags |= os.O_NOFOLLOW
    descriptor = os.open(path, flags, 0o600)
    handle = os.fdopen(descriptor, "a+")
    try:
        fcntl.flock(handle.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
        handle.seek(0)
        handle.truncate()
        handle.write(
            f"pid={os.getpid()} command={Path(sys.argv[0]).name or 'python'}\n"
        )
        handle.flush()
    except BlockingIOError as error:
        handle.seek(0)
        owner = handle.read().strip()
        handle.close()
        detail = f" ({owner})" if owner else ""
        raise LockUnavailableError(f"已有任务占用锁: {path}{detail}") from error
    except Exception:
        handle.close()
        raise
    return handle


def _dataset_lock_path(root: Path) -> Path:
    """
    把数据集的规范化绝对路径映射为系统临时目录中的稳定锁文件名。
    """

    absolute = Path(os.path.abspath(root))
    # 解析父目录但保留末级名称，使数据集尚未创建或删除时仍使用同一把路径锁。
    normalized = absolute.parent.resolve() / absolute.name
    # NFC 和 casefold 让 Unicode 组合形式及大小写别名保守地共享一把锁。
    key = unicodedata.normalize("NFC", os.fspath(normalized)).casefold()
    digest = hashlib.sha256(os.fsencode(key)).hexdigest()[:24]
    return Path(tempfile.gettempdir()) / f"feed-card-dataset-{digest}.lock"


def acquire_dataset_lock(root: Path) -> list[IO[str]]:
    """
    取得单个数据集路径锁，并以列表形式返回以统一组合锁的释放方式。
    """

    return [_acquire(_dataset_lock_path(root))]


def managed_dataset_root(directory: Path) -> Path | None:
    """
    从标准 shots、labels 或 review 目录反推规范化数据集根目录。
    """

    absolute = Path(os.path.abspath(directory)).resolve(strict=False)
    name = unicodedata.normalize("NFC", absolute.name).casefold()
    parent_name = unicodedata.normalize("NFC", absolute.parent.name).casefold()
    if name in {"shots", "labels"} and parent_name == "raw":
        return absolute.parent.parent
    if name == "review":
        return absolute.parent
    return None


def acquire_collection_locks(root: Path, browser_window_id: int) -> list[IO[str]]:
    """
    同时锁定数据集和 Chrome 窗口，避免并发写文件或驱动同一窗口。
    """

    # 所有采集任务都先锁数据集再锁窗口，第二把锁失败时必须释放第一把锁。
    handles = acquire_dataset_lock(root)
    browser_lock = Path(tempfile.gettempdir()) / f"feed-card-dataset-chrome-{browser_window_id}.lock"
    try:
        handles.append(_acquire(browser_lock))
    except Exception:
        release_locks(handles)
        raise
    return handles


def release_locks(handles: list[IO[str]]) -> None:
    """
    按取得顺序的逆序解锁并关闭句柄。
    """

    for handle in reversed(handles):
        try:
            fcntl.flock(handle.fileno(), fcntl.LOCK_UN)
        finally:
            handle.close()
