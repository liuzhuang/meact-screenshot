#!/usr/bin/env python3
"""Collect auto-region diagnostic sessions into an append-only E2E report."""

from __future__ import annotations

import argparse
import json
import shutil
import tempfile
import time
from datetime import datetime
from html.parser import HTMLParser
from pathlib import Path
from urllib.parse import urlparse


class ReportLinks(HTMLParser):
    def __init__(self) -> None:
        super().__init__()
        self.links: list[str] = []

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        if tag != "a":
            return
        href = dict(attrs).get("href")
        if href and href.startswith("recent/") and href.endswith("/report.html"):
            self.links.append(href)


def index_links(index: Path) -> list[str]:
    parser = ReportLinks()
    parser.feed(index.read_text(encoding="utf-8"))
    return parser.links


def completed(index: Path, href: str) -> bool:
    events = index.parent / Path(href).parent / "events.jsonl"
    return events.is_file() and '"event":"runFinished"' in events.read_text(encoding="utf-8")


def wait_for_new(index: Path, known: set[str], timeout: float) -> str:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        for href in index_links(index):
            if href not in known and completed(index, href):
                return href
        time.sleep(0.2)
    raise TimeoutError(f"{timeout:g}s 内未在 {index} 发现完成的新会话")


def read_map(path: Path) -> list[tuple[str, str]]:
    rows: list[tuple[str, str]] = []
    for number, raw in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        if not raw.strip():
            continue
        try:
            url, href = raw.split("\t", 1)
        except ValueError as error:
            raise ValueError(f"{path}:{number}: 需要 URL<TAB>详情链接") from error
        if urlparse(url).scheme not in {"http", "https"}:
            raise ValueError(f"{path}:{number}: 非 HTTP(S) URL")
        rows.append((url, href))
    return rows


def unique_report_dir(root: Path, phase: str) -> Path:
    stem = datetime.now().strftime("%Y%m%d-%H%M%S") + f"-{phase}"
    target = root / stem
    suffix = 2
    while target.exists():
        target = root / f"{stem}-{suffix}"
        suffix += 1
    target.mkdir(parents=True)
    return target


def compact_case(summary: dict, url: str, session: str) -> dict:
    candidates = summary.get("picker", {}).get("finalCandidates", [])
    candidate = candidates[0] if candidates else {}
    return {
        "url": url,
        "session": session,
        "runID": summary.get("runID"),
        "analysisOutcome": summary.get("analysisOutcome"),
        "interactionOutcome": summary.get("interactionOutcome"),
        "durationMs": summary.get("durationMs"),
        "candidateCount": len(candidates),
        "selectedPath": summary.get("picker", {}).get("selectedPath"),
        "rankingScore": candidate.get("rankingScore"),
        "rect": candidate.get("rect"),
        "errors": summary.get("errors", []),
    }


def collect(
    index: Path,
    mapping: Path,
    reports: Path,
    phase: str,
    expected: int | None,
    log: Path | None,
    session_cache: Path | None,
) -> Path:
    rows = read_map(mapping)
    target = unique_report_dir(reports, phase)
    shutil.copy2(index, target / "diagnostics-index.html")
    if log and log.is_file():
        shutil.copy2(log, target / "execution.log")

    cases: list[dict] = []
    for number, (url, href) in enumerate(rows, 1):
        session = Path(href).parent.name
        cached = session_cache / session if session_cache else None
        source = cached if cached and cached.is_dir() else index.parent / Path(href).parent
        if not source.is_dir():
            raise ValueError(f"诊断会话不存在: {href}")
        summary_path = source / "summary.json"
        summary = json.loads(summary_path.read_text(encoding="utf-8"))
        case_dir = target / "cases" / f"{number:02d}-{source.name}"
        case_dir.mkdir(parents=True)
        names = {"summary.json", "events.jsonl", "report.html"}
        names.update(value for value in summary.get("artifacts", {}).values() if isinstance(value, str))
        for name in sorted(names):
            artifact = source / name
            if artifact.is_file():
                shutil.copy2(artifact, case_dir / name)
        cases.append(compact_case(summary, url, source.name))

    wanted = expected if expected is not None else len(rows)
    payload = {
        "phase": phase,
        "createdAt": datetime.now().astimezone().isoformat(),
        "status": "complete" if len(cases) == wanted else "partial",
        "expectedCaseCount": wanted,
        "collectedCaseCount": len(cases),
        "diagnosticsIndex": str(index),
        "cases": cases,
    }
    (target / "report.json").write_text(
        json.dumps(payload, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    lines = [
        f"# 自动拾取 E2E：{phase}",
        "",
        f"- 状态：{payload['status']}",
        f"- 用例：{len(cases)} / {wanted}",
        f"- 生成时间：{payload['createdAt']}",
        "",
        "| # | URL | 会话 | 路径 | 候选 | 耗时 |",
        "|---:|---|---|---|---:|---:|",
    ]
    for number, case in enumerate(cases, 1):
        lines.append(
            f"| {number} | {case['url']} | {case['session']} | "
            f"{case['selectedPath'] or '-'} | {case['candidateCount']} | "
            f"{case['durationMs'] or '-'} ms |"
        )
    (target / "report.md").write_text("\n".join(lines) + "\n", encoding="utf-8")
    return target


def self_test() -> None:
    with tempfile.TemporaryDirectory() as raw:
        root = Path(raw)
        session = root / "diag" / "recent" / "session-1"
        session.mkdir(parents=True)
        (root / "diag" / "index.html").write_text(
            '<a href="recent/session-1/report.html">detail</a>', encoding="utf-8"
        )
        summary = {
            "runID": "RUN-1",
            "analysisOutcome": "candidatesProduced",
            "durationMs": 12,
            "picker": {"selectedPath": "objectness", "finalCandidates": [{"rankingScore": 3}]},
            "artifacts": {"analysisInput": "00-analysis-input.png"},
        }
        (session / "summary.json").write_text(json.dumps(summary), encoding="utf-8")
        (session / "events.jsonl").write_text('{"event":"runFinished"}\n', encoding="utf-8")
        (session / "report.html").write_text("report", encoding="utf-8")
        (session / "00-analysis-input.png").write_bytes(b"png")
        mapping = root / "map.tsv"
        mapping.write_text(
            "https://example.com\t" "recent/session-1/report.html\n", encoding="utf-8"
        )
        index = root / "diag" / "index.html"
        assert wait_for_new(index, set(), 0.1) == "recent/session-1/report.html"
        cache = root / "cache"
        shutil.copytree(session, cache / session.name)
        shutil.rmtree(session)
        output = collect(index, mapping, root / "reports", "before", 1, None, cache)
        report = json.loads((output / "report.json").read_text(encoding="utf-8"))
        assert report["status"] == "complete"
        assert report["cases"][0]["selectedPath"] == "objectness"
        assert (output / "cases" / "01-session-1" / "00-analysis-input.png").is_file()
    print("collect.py self-test passed")


def main() -> None:
    parser = argparse.ArgumentParser()
    subparsers = parser.add_subparsers(dest="command", required=True)

    list_parser = subparsers.add_parser("list")
    list_parser.add_argument("--index", type=Path, required=True)

    wait_parser = subparsers.add_parser("wait")
    wait_parser.add_argument("--index", type=Path, required=True)
    wait_parser.add_argument("--known", type=Path, required=True)
    wait_parser.add_argument("--timeout", type=float, default=12)

    collect_parser = subparsers.add_parser("collect")
    collect_parser.add_argument("--index", type=Path, required=True)
    collect_parser.add_argument("--map", type=Path, required=True)
    collect_parser.add_argument("--reports", type=Path, required=True)
    collect_parser.add_argument("--phase", choices=("before", "after"), required=True)
    collect_parser.add_argument("--expected", type=int)
    collect_parser.add_argument("--log", type=Path)
    collect_parser.add_argument("--session-cache", type=Path)

    subparsers.add_parser("self-test")
    args = parser.parse_args()
    if args.command == "list":
        print("\n".join(index_links(args.index)))
    elif args.command == "wait":
        known = set(args.known.read_text(encoding="utf-8").splitlines())
        print(wait_for_new(args.index, known, args.timeout))
    elif args.command == "collect":
        print(
            collect(
                args.index,
                args.map,
                args.reports,
                args.phase,
                args.expected,
                args.log,
                args.session_cache,
            )
        )
    else:
        self_test()


if __name__ == "__main__":
    main()
