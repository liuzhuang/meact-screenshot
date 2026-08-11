#!/usr/bin/env python3
"""
Use Codex vision to semantically review generated feed-card labels.
"""

import argparse
import hashlib
import json
import os
import random
import shlex
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import datetime, timezone
from pathlib import Path


OUTPUT_SCHEMA = {
    "type": "object",
    "properties": {
        "results": {
            "type": "array",
            "items": {
                "type": "object",
                "properties": {
                    "filename": {"type": "string"},
                    "verdict": {"type": "string", "enum": ["ok", "suspect"]},
                    "missing": {"type": "integer", "minimum": 0},
                    "extra": {
                        "type": "array",
                        "items": {"type": "integer", "minimum": 1},
                    },
                    "bad_edges": {
                        "type": "array",
                        "items": {"type": "integer", "minimum": 1},
                    },
                    "note": {"type": "string"},
                },
                "required": ["filename", "verdict", "missing", "extra", "bad_edges", "note"],
                "additionalProperties": False,
            },
        }
    },
    "required": ["results"],
    "additionalProperties": False,
}


def _atomic_text(path: Path, content: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.parent / f".{path.name}.{os.getpid()}.tmp"
    try:
        temporary.write_text(content, encoding="utf-8")
        temporary.replace(path)
    finally:
        temporary.unlink(missing_ok=True)


def _atomic_json(path: Path, payload: object) -> None:
    _atomic_text(path, json.dumps(payload, ensure_ascii=False, indent=2) + "\n")


def _sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _log_block(value: object) -> str:
    if value is None:
        return "    （空）"
    text = value.decode("utf-8", errors="replace") if isinstance(value, bytes) else str(value)
    return "\n".join(f"    {line}" for line in text.splitlines()) or "    （空）"


def _write_codex_log(path: Path, *, status: str, started_at: datetime, finished_at: datetime | None, duration: float | None, timeout: int, images: list[Path], image_hashes: dict[Path, str], command: list[str], prompt: str, schema_text: str, policy_hash: str, completed: subprocess.CompletedProcess | None, response_text: str | None, response_error: str | None, failure: BaseException | None) -> None:
    stdout = completed.stdout if completed is not None else getattr(failure, "stdout", None) or getattr(failure, "output", None)
    stderr = completed.stderr if completed is not None else getattr(failure, "stderr", None)
    returncode = completed.returncode if completed is not None else "未返回"
    finished = finished_at.isoformat() if finished_at is not None else "未结束"
    elapsed = f"{duration:.3f} 秒" if duration is not None else "未结束"
    exception = f"{type(failure).__name__}: {failure}" if failure is not None else "无"
    response = response_text if response_text is not None else f"（未生成；{response_error or '响应文件尚不可读'}）"
    image_list = "\n".join(f"{index}. `{image}`\n   - SHA-256：`{image_hashes[image]}`" for index, image in enumerate(images, 1))
    content = f"""# Codex CLI 质检调用

- 状态：{status}
- 开始时间：`{started_at.isoformat()}`
- 结束时间：`{finished}`
- 耗时：`{elapsed}`
- 超时：`{timeout} 秒`
- 返回码：`{returncode}`
- 异常：`{exception}`
- 质检策略 SHA-256：`{policy_hash}`

## 附件图片

{image_list}

## 命令

{_log_block(shlex.join(command))}

## 标准输入

{_log_block(prompt)}

## 输出 Schema

{_log_block(schema_text)}

## Codex CLI 最终响应

{_log_block(response)}

## 标准输出

{_log_block(stdout)}

## 标准错误

{_log_block(stderr)}
"""
    _atomic_text(path, content)


def _append_codex_log(path: Path, message: str) -> None:
    if not path.is_file():
        return
    with path.open("a", encoding="utf-8") as handle:
        handle.write(f"\n## 本地校验与重试\n\n{_log_block(message)}\n")


def _prompt(images: list[Path]) -> str:
    mapping = "\n".join(f"{index}. {path.name}" for index, path in enumerate(images, 1))
    return f"""你是内容卡片检测数据集的视觉质检员。只观察附件图片，不调用工具，不修改文件。

附件顺序与文件名：
{mapping}

每张图中的红色矩形是自动标签，矩形左上角红色数字是框编号。逐图独立判断：
- 独立内容卡片通常同时具备头像、作者、时间戳和互动栏，应恰好被一个红框覆盖；结构完整的广告也应标注。
- 浏览器界面、发帖输入框、导航栏、右侧推荐、趋势模块、用户推荐和分区标题不应标注。
- 上下边缘被截断但仍能辨认内容卡片结构时，应框住画面内可见部分；只有极薄、无法辨认的边缘碎片可以忽略。
- 框应贴着卡片视觉背景或分隔线，不能切进相邻卡片，也不能把两条独立内容合成一个框。
- 允许抗锯齿和约 1 至 3 像素的轻微边界差异；只有确定的语义错误或明显错位才判 suspect。

字段规则：
- missing：应标但没有红框的卡片数量。
- extra：不应存在的红框编号。
- bad_edges：边界明显错误的红框编号。
- verdict 仅在 missing=0、extra=[]、bad_edges=[] 时为 ok，否则必须为 suspect。
- note：ok 时为空字符串；suspect 时用中文简述确定的问题。
- 每个附件必须且只能返回一项，filename 必须逐字使用上面的文件名。
"""


def _command(images: list[Path], model: str, schema: Path, response: Path) -> list[str]:
    command = ["codex", "-a", "never", "exec", "--ignore-user-config", "--ephemeral", "--model", model, "--sandbox", "read-only", "--color", "never", "--output-schema", str(schema), "--output-last-message", str(response)]
    for image in images:
        command.extend(("--image", str(image)))
    command.append("-")
    return command


def _qc_policy_sha256(model: str) -> str:
    placeholder = Path("__IMAGE__.png")
    material = {"prompt": _prompt([placeholder]), "schema": OUTPUT_SCHEMA, "command": _command([placeholder], model, Path("__SCHEMA__.json"), Path("__RESPONSE__.json"))}
    return hashlib.sha256(json.dumps(material, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")).hexdigest()


def invoke_codex(images: list[Path], model: str, schema: Path, response: Path, timeout: int, log: Path) -> dict:
    command = _command(images, model, schema, response)
    prompt = _prompt(images)
    schema_text = schema.read_text(encoding="utf-8")
    policy_hash = _qc_policy_sha256(model)
    image_hashes = {image: _sha256(image) for image in images}
    started_at = datetime.now(timezone.utc)
    started = time.monotonic()
    completed = None
    response_text = None
    response_error = None
    failure = None
    _write_codex_log(log, status="执行中", started_at=started_at, finished_at=None, duration=None, timeout=timeout, images=images, image_hashes=image_hashes, command=command, prompt=prompt, schema_text=schema_text, policy_hash=policy_hash, completed=None, response_text=None, response_error=None, failure=None)
    try:
        completed = subprocess.run(command, input=prompt, capture_output=True, text=True, timeout=timeout)
        if completed.returncode:
            detail = completed.stderr.strip() or completed.stdout.strip() or f"exit {completed.returncode}"
            raise RuntimeError(detail[-4000:])
        try:
            response_text = response.read_text(encoding="utf-8")
        except OSError as error:
            response_error = str(error)
            raise RuntimeError(f"无法读取 Codex 最终响应: {error}") from error
        try:
            return json.loads(response_text)
        except json.JSONDecodeError as error:
            raise RuntimeError(f"Codex 输出不是有效 JSON: {error}") from error
    except BaseException as caught:
        failure = caught
        raise
    finally:
        if response_text is None:
            try:
                response_text = response.read_text(encoding="utf-8")
            except OSError as error:
                response_error = response_error or str(error)
        finished_at = datetime.now(timezone.utc)
        _write_codex_log(log, status="响应已解析" if failure is None else "调用失败", started_at=started_at, finished_at=finished_at, duration=time.monotonic() - started, timeout=timeout, images=images, image_hashes=image_hashes, command=command, prompt=prompt, schema_text=schema_text, policy_hash=policy_hash, completed=completed, response_text=response_text, response_error=response_error, failure=failure)
        response.unlink(missing_ok=True)


def _validate_batch(payload: dict, images: list[Path]) -> list[dict]:
    if not isinstance(payload, dict) or not isinstance(payload.get("results"), list):
        raise ValueError("Codex 输出缺少 results 数组")
    expected = {path.name for path in images}
    results = payload["results"]
    names = [item.get("filename") for item in results if isinstance(item, dict)]
    if len(results) != len(images) or set(names) != expected or len(names) != len(set(names)):
        raise ValueError(f"Codex 返回的文件名与批次不一致: expected={sorted(expected)} actual={names}")
    validated = []
    for item in results:
        if set(item) != {"filename", "verdict", "missing", "extra", "bad_edges", "note"}:
            raise ValueError(f"{item.get('filename')}: 字段结构无效")
        missing = item["missing"]
        extra = item["extra"]
        bad_edges = item["bad_edges"]
        if not isinstance(missing, int) or missing < 0 or not isinstance(extra, list) or not isinstance(bad_edges, list):
            raise ValueError(f"{item['filename']}: 问题字段类型无效")
        issue = missing > 0 or bool(extra) or bool(bad_edges)
        if any(not isinstance(value, int) or value < 1 for value in extra + bad_edges):
            raise ValueError(f"{item['filename']}: 框编号无效")
        if item["verdict"] != ("suspect" if issue else "ok"):
            raise ValueError(f"{item['filename']}: verdict 与问题字段矛盾")
        note = item["note"]
        if not isinstance(note, str) or (issue and not note.strip()) or (not issue and note):
            raise ValueError(f"{item['filename']}: note 与 verdict 矛盾")
        validated.append(item)
    return validated


def _existing_result(path: Path, image_hash: str, model: str, policy_hash: str) -> dict | None:
    try:
        payload = json.loads(path.read_text(encoding="utf-8"))
    except (json.JSONDecodeError, OSError):
        return None
    if payload.get("reviewSha256") != image_hash or payload.get("model") != model or payload.get("qcPolicySha256") != policy_hash:
        return None
    log_relative = payload.get("codexCliLog")
    log_hash = payload.get("codexCliLogSha256")
    if not isinstance(log_relative, str) or not isinstance(log_hash, str) or Path(log_relative).is_absolute():
        return None
    output = path.parent.parent.resolve()
    log_path = (output / log_relative).resolve()
    if output not in log_path.parents or not log_path.is_file() or _sha256(log_path) != log_hash:
        return None
    try:
        return _validate_batch({"results": [{key: payload[key] for key in ("filename", "verdict", "missing", "extra", "bad_edges", "note")}]}, [Path(payload["filename"])])[0]
    except (KeyError, TypeError, ValueError):
        return None


def _run_batch(images: list[Path], hashes: dict[str, str], model: str, schema: Path, response_dir: Path, log_dir: Path, timeout: int, retries: int, invoker) -> tuple[list[dict], Path]:
    error = None
    batch_id = hashlib.sha256("|".join(path.name for path in images).encode()).hexdigest()[:16]
    for attempt in range(1, retries + 1):
        response = response_dir / f"response-{log_dir.name}-{batch_id}-{attempt}.json"
        log = log_dir / f"batch-{batch_id}-attempt-{attempt}.md"
        try:
            results = _validate_batch(invoker(images, model, schema, response, timeout, log), images)
            for image in images:
                if _sha256(image) != hashes[image.name]:
                    raise RuntimeError(f"质检期间审核图发生变化: {image}")
            if not log.is_file():
                raise RuntimeError(f"Codex 调用完成但日志不存在: {log}")
            _append_codex_log(log, "结构校验和图片 SHA-256 复检通过；本批结果将写入逐图结果文件。")
            return results, log
        except (OSError, RuntimeError, subprocess.TimeoutExpired, ValueError) as caught:
            error = caught
            if attempt < retries:
                delay = min(2 ** attempt, 10)
                _append_codex_log(log, f"本次调用未通过：{type(caught).__name__}: {caught}\n将在 {delay} 秒后执行第 {attempt + 1} 次尝试。")
                time.sleep(delay)
            else:
                _append_codex_log(log, f"本次调用未通过：{type(caught).__name__}: {caught}\n已达到 {retries} 次尝试上限，本批记为失败。")
    raise RuntimeError(f"批次重试 {retries} 次后仍失败: {error}")


def _chunks(items: list[Path], size: int) -> list[list[Path]]:
    return [items[index:index + size] for index in range(0, len(items), size)]


def run_qc(review_dir: Path, output: Path, *, model: str = "gpt-5.6-luna", batch_size: int = 4, workers: int = 2, timeout: int = 180, retries: int = 3, expected_count: int | None = None, limit: int | None = None, seed: int = 1, invoker=invoke_codex) -> dict:
    review_dir = review_dir.resolve()
    output = output.resolve()
    if review_dir.is_symlink() or not review_dir.is_dir():
        raise ValueError(f"审核图目录不存在或不安全: {review_dir}")
    if output.is_symlink() or output == review_dir or review_dir in output.parents:
        raise ValueError("输出目录不能是审核图目录或其子目录")
    if batch_size <= 0 or workers <= 0 or timeout <= 0 or retries <= 0 or (limit is not None and limit <= 0):
        raise ValueError("batch-size、workers、timeout、retries 和 limit 必须大于 0")
    images = sorted(review_dir.glob("*.png"))
    if not images or any(path.is_symlink() for path in images):
        raise ValueError("审核图为空或包含符号链接")
    if expected_count is not None and len(images) != expected_count:
        raise ValueError(f"审核图数量 {len(images)}，预期 {expected_count}")

    hashes = {path.name: _sha256(path) for path in images}
    result_dir = output / "results"
    response_dir = output / ".responses"
    result_dir.mkdir(parents=True, exist_ok=True)
    response_dir.mkdir(parents=True, exist_ok=True)
    schema = output / "output-schema.json"
    _atomic_json(schema, OUTPUT_SCHEMA)
    policy_hash = _qc_policy_sha256(model)
    run_id = f"{datetime.now(timezone.utc):%Y%m%dT%H%M%S%fZ}-{os.getpid()}"
    log_dir = output / "codex-cli-logs" / run_id

    results_by_name = {}
    pending = []
    for image in images:
        result_path = result_dir / f"{image.stem}.json"
        existing = _existing_result(result_path, hashes[image.name], model, policy_hash)
        if existing is None:
            pending.append(image)
        else:
            results_by_name[image.name] = json.loads(result_path.read_text(encoding="utf-8"))
    selected = pending[:limit] if limit is not None else pending
    failures = []
    batches = _chunks(selected, batch_size)
    if batches:
        print(json.dumps({"status": "codex_cli_logging", "path": str(log_dir), "plannedBatches": len(batches)}, ensure_ascii=False), flush=True)
    with ThreadPoolExecutor(max_workers=workers) as executor:
        futures = {executor.submit(_run_batch, batch, hashes, model, schema, response_dir, log_dir, timeout, retries, invoker): batch for batch in batches}
        for future in as_completed(futures):
            batch = futures[future]
            try:
                batch_results, batch_log = future.result()
            except Exception as error:
                failures.append({"files": [path.name for path in batch], "error": str(error), "codexCliLogDir": str(log_dir)})
                print(json.dumps({"status": "batch_error", "files": [path.name for path in batch], "error": str(error)}, ensure_ascii=False), file=sys.stderr, flush=True)
                continue
            checked_at = datetime.now(timezone.utc).isoformat()
            batch_log_relative = str(batch_log.relative_to(output))
            batch_log_hash = _sha256(batch_log)
            for item in batch_results:
                enriched = {**item, "reviewSha256": hashes[item["filename"]], "model": model, "qcPolicySha256": policy_hash, "codexCliLog": batch_log_relative, "codexCliLogSha256": batch_log_hash, "checkedAt": checked_at}
                _atomic_json(result_dir / f"{Path(item['filename']).stem}.json", enriched)
                results_by_name[item["filename"]] = enriched
            print(json.dumps({"status": "batch_complete", "processed": len(results_by_name), "total": len(images), "files": [path.name for path in batch]}, ensure_ascii=False), flush=True)

    for image in images:
        result_path = result_dir / f"{image.stem}.json"
        existing = _existing_result(result_path, hashes[image.name], model, policy_hash)
        if existing is not None:
            results_by_name[image.name] = json.loads(result_path.read_text(encoding="utf-8"))
    ordered = [results_by_name[path.name] for path in images if path.name in results_by_name]
    suspects = [result for result in ordered if result["verdict"] == "suspect"]
    ok = [result for result in ordered if result["verdict"] == "ok"]
    manual_ok_count = min(len(ok), max(1, round(len(ok) * 0.05))) if ok else 0
    manual_ok = random.Random(seed).sample(ok, manual_ok_count) if manual_ok_count else []
    _atomic_text(output / "results.jsonl", "".join(json.dumps(result, ensure_ascii=False) + "\n" for result in ordered))
    _atomic_json(output / "suspect.json", {"model": model, "count": len(suspects), "results": suspects})
    _atomic_json(output / "manual-ok-sample.json", {"seed": seed, "ratio": 0.05, "count": len(manual_ok), "results": manual_ok})
    if failures:
        _atomic_json(output / "failures.json", failures)
    else:
        (output / "failures.json").unlink(missing_ok=True)
    status = "complete" if len(ordered) == len(images) and not failures else "partial"
    log_dirs = {str((output / result["codexCliLog"]).parent) for result in ordered}
    if log_dir.is_dir():
        log_dirs.add(str(log_dir))
    report = {"status": status, "model": model, "reviewDir": str(review_dir), "output": str(output), "qcPolicySha256": policy_hash, "codexCliLogDirs": sorted(log_dirs), "total": len(images), "processed": len(ordered), "ok": len(ok), "suspect": len(suspects), "manualOkSample": len(manual_ok), "failedBatches": len(failures)}
    _atomic_json(output / "summary.json", report)
    return report


def main() -> int:
    parser = argparse.ArgumentParser(description="使用 Codex CLI 视觉模型批量检查内容卡片标签")
    parser.add_argument("--review-dir", type=Path, default=Path("feed_dataset/review"))
    parser.add_argument("--out", type=Path, default=Path("collection_logs/feed-card-qc-luna-v2"))
    parser.add_argument("--model", default="gpt-5.6-luna")
    parser.add_argument("--batch-size", type=int, default=4)
    parser.add_argument("--workers", type=int, default=2)
    parser.add_argument("--timeout", type=int, default=180)
    parser.add_argument("--retries", type=int, default=3)
    parser.add_argument("--expected-count", type=int)
    parser.add_argument("--limit", type=int, help="仅处理本次尚未完成的前 N 张，用于校准")
    parser.add_argument("--seed", type=int, default=1)
    args = parser.parse_args()
    try:
        report = run_qc(args.review_dir, args.out, model=args.model, batch_size=args.batch_size, workers=args.workers, timeout=args.timeout, retries=args.retries, expected_count=args.expected_count, limit=args.limit, seed=args.seed)
    except (OSError, RuntimeError, TypeError, ValueError) as error:
        print(json.dumps({"status": "error", "error": str(error)}, ensure_ascii=False), file=sys.stderr)
        return 2
    print(json.dumps(report, ensure_ascii=False, indent=2))
    return 0 if report["failedBatches"] == 0 else 1


if __name__ == "__main__":
    raise SystemExit(main())
