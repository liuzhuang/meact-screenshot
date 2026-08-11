#!/usr/bin/env python3
"""
Audit dataset artifacts and quarantine unsafe samples.
"""

import argparse
import json
import sys
from dataclasses import dataclass
from pathlib import Path

from .collector import reject
from .dataset_integrity import artifact_paths, validate_sample
from .dataset_lock import LockUnavailableError, acquire_dataset_lock, release_locks


@dataclass(frozen=True)
class Finding:
    """
    记录一次审计发现；movable 仅表示可隔离，不保证本次扫描一定执行移动。
    """

    reason: str
    stems: tuple[str, ...]
    paths: tuple[Path, ...]
    detail: str
    movable: bool

    def as_dict(self, root: Path) -> dict:
        """
        把受管路径转换为相对数据集根目录的 JSON 报告字段。
        """

        return {"reason": self.reason, "stems": list(self.stems), "paths": [str(path.relative_to(root)) for path in self.paths], "detail": self.detail, "movable": self.movable}


def directory_is_safe(root: Path, directory: Path, findings: list[Finding], reported: set[Path]) -> bool:
    """
    逐级检查受管目录，不遍历符号链接或被普通文件占用的路径。
    """

    current = root
    # 每一级父目录都必须可信，不能只检查最终的 shots、labels、review 或 rejected。
    for part in directory.relative_to(root).parts:
        current /= part
        if current.is_symlink() or (current.exists() and not current.is_dir()):
            if current not in reported:
                findings.append(Finding("unsafe_path", (), (current,), "受管路径及其父目录必须是普通目录", False))
                reported.add(current)
            return False
    return True


def discover_stems(root: Path) -> tuple[set[str], list[Finding]]:
    """
    收集有效区出现过的样本 stem，并报告中断隔离和不受管路径。
    """

    stems: set[str] = set()
    findings: list[Finding] = []
    reported: set[Path] = set()
    rejected = root / "rejected"
    if directory_is_safe(root, rejected, findings, reported) and rejected.exists():
        for path in sorted(rejected.iterdir()):
            if not (path.name.startswith(".") and path.name.endswith(".moving")):
                continue
            stem = path.name[1 : -len(".moving")]
            if path.is_symlink() or not path.is_dir() or not stem:
                findings.append(Finding("unsafe_path", (), (path,), "隔离临时路径必须是普通目录", False))
            # 源四件套均已搬空时，临时目录只差最后一次原子改名即可完成隔离。
            elif not any(candidate.exists() for candidate in artifact_paths(root, stem)):
                findings.append(Finding("interrupted_quarantine", (stem,), (path,), "上次隔离已搬完文件，但尚未切换为最终目录", True))
    # 只从三个固定受管目录识别四件套文件，其他目录和后缀不会被推断为样本。
    directory_specs = ((root / "raw" / "shots", {".png", ".json"}), (root / "raw" / "labels", {".txt"}), (root / "review", {".png"}))
    for directory, suffixes in directory_specs:
        if not directory_is_safe(root, directory, findings, reported):
            continue
        if not directory.exists():
            continue
        for path in sorted(directory.iterdir()):
            if path.is_symlink():
                findings.append(Finding("symlink", (), (path,), "受管目录中的符号链接不会自动处理", False))
            # collect_one 在同名截图采集期间创建该文件；存在时整次自动隔离必须停止。
            elif path.name.endswith(".lock"):
                findings.append(Finding("active_lock", (), (path,), "检测到采集锁，清理不能与采集同时执行", False))
            elif path.is_file() and not path.name.startswith(".") and path.suffix in suffixes:
                stems.add(path.stem)
            else:
                findings.append(Finding("unexpected_file", (), (path,), "受管目录中的未知文件不会自动处理", False))
    return stems, findings


def scan_dataset(root: Path) -> tuple[list[Finding], int]:
    """
    验证每个 stem 的四件套，并按截图哈希识别重复样本和标签冲突。
    """

    if root.is_symlink():
        raise ValueError("数据集根目录不能是符号链接")
    stems, findings = discover_stems(root)
    valid: dict[str, tuple[str, str, tuple[Path, ...]]] = {}
    for stem in sorted(stems):
        paths = artifact_paths(root, stem)
        # stem 可由四件套中的任一文件发现，因此残缺项只携带仍实际存在的文件。
        existing = tuple(path for path in paths if path.is_file())
        if len(existing) != len(paths):
            missing = [str(path.relative_to(root)) for path in paths if not path.is_file()]
            findings.append(Finding("incomplete", (stem,), existing, "缺少 " + ", ".join(missing), True))
            continue
        try:
            shot_hash, labels = validate_sample(paths)
        except (json.JSONDecodeError, KeyError, OSError, TypeError, ValueError) as error:
            findings.append(Finding("invalid", (stem,), paths, str(error), True))
            continue
        valid[stem] = (shot_hash, labels, paths)

    # 哈希相同表示截图字节完全相同；只有标签文本也相同时才自动保留字典序首项。
    hashes: dict[str, list[str]] = {}
    for stem, (shot_hash, _, _) in valid.items():
        hashes.setdefault(shot_hash, []).append(stem)
    for duplicate_stems in hashes.values():
        if len(duplicate_stems) < 2:
            continue
        duplicate_stems.sort()
        labels = {valid[stem][1] for stem in duplicate_stems}
        if len(labels) != 1:
            findings.append(Finding("duplicate_conflict", tuple(duplicate_stems), tuple(path for stem in duplicate_stems for path in valid[stem][2]), "相同截图对应不同标签，需要人工选择保留样本", False))
            continue
        kept = duplicate_stems[0]
        for stem in duplicate_stems[1:]:
            findings.append(Finding("duplicate", (stem,), valid[stem][2], f"截图和标签与 {kept} 完全重复", True))
    findings.sort(key=lambda finding: (finding.reason, finding.stems))
    return findings, len(valid)


def apply_findings(root: Path, findings: list[Finding]) -> int:
    """
    在全局安全条件满足时隔离 movable 发现，并返回实际处理的发现数。
    """

    # 任一采集锁、符号链接或不安全父目录都会阻止全部移动，避免只清理到一半。
    if any(finding.reason in {"active_lock", "symlink", "unsafe_path"} for finding in findings):
        return 0
    movable = [finding for finding in findings if finding.movable]
    for finding in movable:
        # 中断隔离的源文件可能已全部搬走，传入完整路径可让 reject 复用临时目录并完成改名。
        paths = artifact_paths(root, finding.stems[0]) if finding.reason == "interrupted_quarantine" else finding.paths
        reject(root, finding.stems[0], *paths, cleanup={"reason": finding.reason, "detail": finding.detail})
    return len(movable)


def audit_dataset(root: Path, *, apply: bool = False) -> tuple[dict, int]:
    """
    在数据集锁内执行预览或隔离，返回结构化报告和 CLI 状态码。
    """

    if root.is_symlink():
        raise ValueError("数据集根目录不能是符号链接")
    lock_handles = acquire_dataset_lock(root)
    try:
        findings, complete_samples = scan_dataset(root)
        moved = apply_findings(root, findings) if apply else 0
        # 发生移动后重新扫描有效区，remaining 反映隔离后的状态，findings 保留本次原始报告。
        remaining, _ = scan_dataset(root) if apply and moved else (findings, 0)
        report = {"status": "clean" if not remaining else "issues", "mode": "apply" if apply else "dry-run", "root": str(root), "completeSamples": complete_samples, "found": len(findings), "moved": moved, "remaining": len(remaining), "findings": [finding.as_dict(root) for finding in findings]}
        return report, 0 if not remaining else 1
    finally:
        release_locks(lock_handles)


def main() -> int:
    """
    解析 feed-card-audit 参数；返回 0、1、2 表示干净、仍有问题、执行失败。
    """

    parser = argparse.ArgumentParser(description="检查数据集并隔离残缺、损坏或重复样本")
    parser.add_argument("--out", type=Path, default=Path("feed_dataset"))
    parser.add_argument("--apply", action="store_true", help="把可安全处理的异常样本移入 rejected；默认只预览")
    args = parser.parse_args()
    if not args.out.is_dir():
        parser.error(f"数据集目录不存在: {args.out}")
    try:
        report, returncode = audit_dataset(args.out, apply=args.apply)
    except (LockUnavailableError, OSError, TypeError, ValueError) as error:
        print(json.dumps({"status": "error", "root": str(args.out), "error": str(error)}, ensure_ascii=False), file=sys.stderr)
        return 2
    print(json.dumps(report, ensure_ascii=False, indent=2))
    return returncode


if __name__ == "__main__":
    raise SystemExit(main())
