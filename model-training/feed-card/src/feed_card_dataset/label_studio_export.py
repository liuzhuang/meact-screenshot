#!/usr/bin/env python3
"""Export collected YOLO labels as Label Studio prediction tasks."""

import argparse
import hashlib
import json
import os
import sys
import xml.etree.ElementTree as ET
from pathlib import Path
from urllib.error import HTTPError, URLError
from urllib.parse import quote, urlsplit, urlunsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener

from .dataset_integrity import validate_label, validate_png
from .dataset_lock import (
    LockUnavailableError,
    acquire_dataset_lock,
    release_locks,
)
from .prepare_dataset import _load_samples


LABEL_CONFIG = """<View>
  <Image name="image" value="$image" zoom="true" zoomControl="true"/>
  <RectangleLabels name="label" toName="image">
    <Label value="content_block" background="#FF6B6B"/>
  </RectangleLabels>
  <Choices name="review_status" toName="image" choice="single-radio" required="true">
    <Choice value="corrected"/>
    <Choice value="exclude"/>
  </Choices>
</View>"""


class LabelStudioApiError(RuntimeError):
    """A Label Studio request failed or returned an invalid response."""


class _NoRedirect(HTTPRedirectHandler):
    def redirect_request(
        self, request, file_pointer, code, message, headers, url
    ):
        return None


def _normalize_api_url(value: str) -> str:
    parts = urlsplit(value.strip())
    if (
        parts.scheme not in {"http", "https"}
        or not parts.netloc
        or parts.username
        or parts.password
        or parts.query
        or parts.fragment
    ):
        raise ValueError(f"Label Studio URL 无效: {value}")
    return urlunsplit(
        (parts.scheme, parts.netloc, parts.path.rstrip("/"), "", "")
    )


def _request_json(
    api_url: str,
    path: str,
    *,
    method: str,
    payload: object | None = None,
    authorization: str | None = None,
    timeout: int = 30,
) -> dict | list:
    body = None
    headers = {"Accept": "application/json"}
    if payload is not None:
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        headers["Content-Type"] = "application/json"
    if authorization:
        headers["Authorization"] = authorization
    request = Request(
        f"{api_url}{path}", data=body, headers=headers, method=method
    )
    try:
        with build_opener(_NoRedirect).open(request, timeout=timeout) as response:
            content = response.read()
    except HTTPError as error:
        detail = error.read(4000).decode("utf-8", errors="replace").strip()
        raise LabelStudioApiError(
            f"Label Studio API {error.code}: {detail or error.reason}"
        ) from error
    except URLError as error:
        raise LabelStudioApiError(
            f"无法连接 Label Studio: {error.reason}"
        ) from error
    try:
        result = json.loads(content)
    except json.JSONDecodeError as error:
        raise LabelStudioApiError("Label Studio API 返回的不是 JSON") from error
    if not isinstance(result, (dict, list)):
        raise LabelStudioApiError("Label Studio API 返回结构无效")
    return result


def _authorization(
    api_url: str,
    api_key: str,
    token_type: str,
    timeout: int,
    requester,
) -> str:
    if token_type == "legacy":
        return f"Token {api_key}"
    if token_type != "personal":
        raise ValueError(f"不支持的 token 类型: {token_type}")
    try:
        response = requester(
            api_url,
            "/api/token/refresh",
            method="POST",
            payload={"refresh": api_key},
            timeout=timeout,
        )
    except LabelStudioApiError as error:
        raise LabelStudioApiError(
            str(error).replace(api_key, "<redacted>")
        ) from error
    if not isinstance(response, dict):
        raise LabelStudioApiError("个人令牌刷新接口返回结构无效")
    access = response.get("access")
    if not isinstance(access, str) or not access:
        raise LabelStudioApiError("个人令牌未能换取短期访问令牌")
    return f"Bearer {access}"


def _validate_project(project: dict, *, allow_nonempty: bool) -> int:
    project_id = project.get("id")
    if (
        isinstance(project_id, bool)
        or not isinstance(project_id, int)
        or project_id <= 0
    ):
        raise LabelStudioApiError("Label Studio 项目缺少有效 id")
    task_number = project.get("task_number")
    if (
        isinstance(task_number, bool)
        or not isinstance(task_number, int)
        or task_number < 0
    ):
        raise LabelStudioApiError(f"项目 {project_id} 缺少有效任务数")
    if task_number and not allow_nonempty:
        raise ValueError(
            f"项目 {project_id} 已有 {task_number} 个任务；"
            "如确认追加，请使用 --allow-nonempty-project"
        )

    try:
        root = ET.fromstring(project["label_config"])
    except (ET.ParseError, KeyError, TypeError) as error:
        raise ValueError(f"项目 {project_id} 的标签配置无效") from error
    elements = list(root.iter())
    image_ok = any(
        element.tag.rsplit("}", 1)[-1] == "Image"
        and element.get("name") == "image"
        and element.get("value") == "$image"
        for element in elements
    )
    rectangle_ok = False
    for element in elements:
        if (
            element.tag.rsplit("}", 1)[-1] != "RectangleLabels"
            or element.get("name") != "label"
            or element.get("toName") != "image"
        ):
            continue
        rectangle_ok = any(
            child.tag.rsplit("}", 1)[-1] == "Label"
            and child.get("value") == "content_block"
            for child in element
        )
        if rectangle_ok:
            break
    review_status_ok = False
    for element in elements:
        if (
            element.tag.rsplit("}", 1)[-1] != "Choices"
            or element.get("name") != "review_status"
            or element.get("toName") != "image"
            or element.get("choice") != "single-radio"
            or element.get("required") != "true"
        ):
            continue
        values = {
            child.get("value")
            for child in element
            if child.tag.rsplit("}", 1)[-1] == "Choice"
        }
        review_status_ok = values == {"corrected", "exclude"}
        if review_status_ok:
            break
    if not (image_ok and rectangle_ok and review_status_ok):
        raise ValueError(
            f"项目 {project_id} 的标签配置必须包含 image、label、"
            "content_block 和必填 review_status"
        )
    return project_id


def _ensure_local_files_storage(
    api_url: str,
    authorization: str,
    project_id: int,
    local_files_path: Path,
    timeout: int,
    requester,
) -> dict:
    storage_path = os.path.normpath(os.fspath(local_files_path))
    response = requester(
        api_url,
        f"/api/storages/localfiles/?project={project_id}",
        method="GET",
        authorization=authorization,
        timeout=timeout,
    )
    storages = (
        response.get("results") if isinstance(response, dict) else response
    )
    if not isinstance(storages, list):
        raise LabelStudioApiError("本地文件存储列表返回结构无效")
    for storage in storages:
        if not isinstance(storage, dict):
            raise LabelStudioApiError("本地文件存储列表包含无效记录")
        path = storage.get("path")
        if isinstance(path, str) and os.path.normpath(path) == storage_path:
            storage_id = storage.get("id")
            if (
                isinstance(storage_id, bool)
                or not isinstance(storage_id, int)
                or storage_id <= 0
            ):
                raise LabelStudioApiError("已有本地文件存储缺少有效 id")
            return {
                "id": storage_id,
                "path": storage_path,
                "created": False,
            }

    storage = requester(
        api_url,
        "/api/storages/localfiles/",
        method="POST",
        payload={
            "project": project_id,
            "title": "Feed Card Images",
            "path": storage_path,
            "use_blob_urls": True,
        },
        authorization=authorization,
        timeout=timeout,
    )
    if not isinstance(storage, dict):
        raise LabelStudioApiError("新建本地文件存储响应结构无效")
    storage_id = storage.get("id")
    returned_path = storage.get("path")
    if (
        isinstance(storage_id, bool)
        or not isinstance(storage_id, int)
        or storage_id <= 0
    ):
        raise LabelStudioApiError("新建本地文件存储响应缺少有效 id")
    if (
        not isinstance(returned_path, str)
        or os.path.normpath(returned_path) != storage_path
    ):
        raise LabelStudioApiError("新建本地文件存储返回路径不一致")
    return {
        "id": storage_id,
        "path": storage_path,
        "created": True,
    }


def import_label_studio_tasks(
    tasks: list[dict],
    api_url: str,
    api_key: str,
    *,
    local_files_path: Path,
    project_id: int | None = None,
    project_title: str | None = None,
    token_type: str = "personal",
    timeout: int = 30,
    allow_nonempty: bool = False,
    requester=_request_json,
) -> dict:
    """Create or validate a project, then import prediction tasks through API."""

    if not tasks:
        raise ValueError("没有可导入的 Label Studio 任务")
    if (project_id is None) == (project_title is None):
        raise ValueError("project-id 和 create-project 必须且只能指定一个")
    if project_id is not None and (
        isinstance(project_id, bool)
        or not isinstance(project_id, int)
        or project_id <= 0
    ):
        raise ValueError("project-id 必须是大于 0 的整数")
    if project_title is not None:
        project_title = project_title.strip()
        if not 3 <= len(project_title) <= 50:
            raise ValueError("项目标题长度必须为 3–50 个字符")
    if not api_key.strip():
        raise ValueError("Label Studio API key 不能为空")
    if (
        isinstance(timeout, bool)
        or not isinstance(timeout, int)
        or timeout <= 0
    ):
        raise ValueError("api-timeout 必须是大于 0 的整数")
    local_files_path = Path(local_files_path)
    if not local_files_path.is_absolute():
        raise ValueError("local-files-path 必须是绝对路径")

    api_key = api_key.strip()
    api_url = _normalize_api_url(api_url)
    authorization = _authorization(
        api_url, api_key, token_type, timeout, requester
    )
    created = project_title is not None
    if created:
        created_project = requester(
            api_url,
            "/api/projects",
            method="POST",
            payload={
                "title": project_title,
                "label_config": LABEL_CONFIG,
                "show_collab_predictions": True,
            },
            authorization=authorization,
            timeout=timeout,
        )
        if not isinstance(created_project, dict):
            raise LabelStudioApiError("新建项目响应结构无效")
        expected_id = created_project.get("id")
        if (
            isinstance(expected_id, bool)
            or not isinstance(expected_id, int)
            or expected_id <= 0
        ):
            raise LabelStudioApiError("新建项目响应缺少有效 id")
        try:
            project = requester(
                api_url,
                f"/api/projects/{expected_id}",
                method="GET",
                authorization=authorization,
                timeout=timeout,
            )
        except Exception as error:
            raise LabelStudioApiError(
                f"项目 {expected_id} 已创建，但读取项目详情失败: {error}"
            ) from error
    else:
        expected_id = project_id
        project = requester(
            api_url,
            f"/api/projects/{project_id}",
            method="GET",
            authorization=authorization,
            timeout=timeout,
        )
    if not isinstance(project, dict):
        raise LabelStudioApiError("项目详情响应结构无效")
    target_id = _validate_project(project, allow_nonempty=allow_nonempty)
    if target_id != expected_id:
        raise LabelStudioApiError(
            f"Label Studio 返回项目 id {target_id}，预期 {expected_id}"
        )

    try:
        local_files_storage = _ensure_local_files_storage(
            api_url,
            authorization,
            target_id,
            local_files_path,
            timeout,
            requester,
        )
    except Exception as error:
        if created:
            raise LabelStudioApiError(
                f"项目 {target_id} 已创建，但本地文件存储配置失败: {error}"
            ) from error
        raise

    try:
        imported = requester(
            api_url,
            f"/api/projects/{target_id}/import",
            method="POST",
            payload=tasks,
            authorization=authorization,
            timeout=timeout,
        )
    except Exception as error:
        if created:
            raise LabelStudioApiError(
                f"项目 {target_id} 已创建，但任务导入失败: {error}"
            ) from error
        raise
    if not isinstance(imported, dict):
        raise LabelStudioApiError("任务导入响应结构无效")

    task_count = imported.get("task_count")
    prediction_count = imported.get("predictions_count")
    if task_count is not None:
        if (
            isinstance(task_count, bool)
            or not isinstance(task_count, int)
            or task_count != len(tasks)
        ):
            raise LabelStudioApiError(
                f"项目 {target_id} 返回任务数 {task_count}，预期 {len(tasks)}"
            )
    if prediction_count is not None:
        if (
            isinstance(prediction_count, bool)
            or not isinstance(prediction_count, int)
            or prediction_count != len(tasks)
        ):
            raise LabelStudioApiError(
                f"项目 {target_id} 返回预标注数 {prediction_count}，"
                f"预期 {len(tasks)}"
            )
    return {
        "apiUrl": api_url,
        "projectId": target_id,
        "projectTitle": project.get("title", project_title),
        "projectCreated": created,
        "projectUrl": f"{api_url}/projects/{target_id}/data",
        "localFilesStorage": local_files_storage,
        "importedTasks": task_count,
        "importedPredictions": prediction_count,
        "importId": imported.get("import"),
    }


def _prediction_results(
    labels: str,
    image_width: int,
    image_height: int,
) -> list[dict]:
    """Convert normalized YOLO boxes to Label Studio percentages."""

    results = []
    for index, line in enumerate(labels.splitlines(), 1):
        _, x_center, y_center, width, height = line.split()
        x_center, y_center, width, height = map(
            float, (x_center, y_center, width, height)
        )
        left = max(0.0, x_center - width / 2) * 100
        top = max(0.0, y_center - height / 2) * 100
        right = min(1.0, x_center + width / 2) * 100
        bottom = min(1.0, y_center + height / 2) * 100
        results.append(
            {
                "id": f"box-{index}",
                "from_name": "label",
                "to_name": "image",
                "type": "rectanglelabels",
                "original_width": image_width,
                "original_height": image_height,
                "image_rotation": 0,
                "value": {
                    "x": round(left, 6),
                    "y": round(top, 6),
                    "width": round(right - left, 6),
                    "height": round(bottom - top, 6),
                    "rotation": 0,
                    "rectanglelabels": ["content_block"],
                },
            }
        )
    return results


def _load_qc_manifest(path: Path) -> dict[str, dict]:
    if path.is_symlink() or not path.is_file():
        raise ValueError(f"QC manifest 不存在或不安全: {path}")
    path = path.resolve()
    payload = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(payload, dict) or not isinstance(payload.get("results"), list):
        raise ValueError(f"QC manifest 缺少 results 数组: {path}")
    results = payload["results"]
    count = payload.get("count")
    if isinstance(count, bool) or not isinstance(count, int) or count != len(results):
        raise ValueError(f"QC manifest count 与 results 数量不一致: {path}")

    by_filename = {}
    for index, item in enumerate(results, 1):
        if not isinstance(item, dict):
            raise ValueError(f"QC manifest 第 {index} 项不是对象")
        filename = item.get("filename")
        verdict = item.get("verdict")
        missing = item.get("missing")
        extra = item.get("extra")
        bad_edges = item.get("bad_edges")
        note = item.get("note")
        if (
            not isinstance(filename, str)
            or Path(filename).name != filename
            or not filename.endswith(".png")
        ):
            raise ValueError(f"QC manifest 第 {index} 项文件名无效")
        if filename in by_filename:
            raise ValueError(f"QC manifest 文件名重复: {filename}")
        if verdict not in {"ok", "suspect"}:
            raise ValueError(f"{filename}: QC verdict 无效")
        if isinstance(missing, bool) or not isinstance(missing, int) or missing < 0:
            raise ValueError(f"{filename}: QC missing 无效")
        if not isinstance(extra, list) or not isinstance(bad_edges, list):
            raise ValueError(f"{filename}: QC 框编号字段无效")
        if any(
            isinstance(value, bool) or not isinstance(value, int) or value < 1
            for value in extra + bad_edges
        ):
            raise ValueError(f"{filename}: QC 框编号无效")
        issue = missing > 0 or bool(extra) or bool(bad_edges)
        if verdict != ("suspect" if issue else "ok"):
            raise ValueError(f"{filename}: QC verdict 与问题字段矛盾")
        if not isinstance(note, str) or (issue and not note.strip()):
            raise ValueError(f"{filename}: QC note 无效")
        source = item.get("source", path.name)
        if not isinstance(source, str) or not source:
            raise ValueError(f"{filename}: QC source 无效")
        by_filename[filename] = {
            "verdict": verdict,
            "missing": missing,
            "extra": extra,
            "bad_edges": bad_edges,
            "note": note,
            "source": source,
        }
    return by_filename


def export_label_studio_tasks(
    source: Path,
    output: Path,
    *,
    model_version: str = "dom-v1",
    expected_count: int | None = None,
    qc_manifest: Path | None = None,
    only_suspect: bool = False,
    force: bool = False,
) -> dict:
    """Validate a collected dataset and write Label Studio prediction tasks."""

    if source.is_symlink() or not source.is_dir():
        raise ValueError(f"数据集目录不存在或不安全: {source}")
    if not model_version.strip():
        raise ValueError("model-version 不能为空")
    if expected_count is not None and (
        isinstance(expected_count, bool)
        or not isinstance(expected_count, int)
        or expected_count <= 0
    ):
        raise ValueError("expected-count 必须是大于 0 的整数")
    if only_suspect and qc_manifest is None:
        raise ValueError("only-suspect 必须同时指定 qc-manifest")

    source = source.resolve()
    if output.is_symlink():
        raise ValueError(f"输出文件不能是符号链接: {output}")
    output = output.resolve()
    if output == source or output.is_relative_to(source):
        raise ValueError("Label Studio 任务文件不能写入受管数据集目录")
    if output.exists() and not force:
        raise FileExistsError(f"输出文件已存在: {output}")
    qc_results = _load_qc_manifest(qc_manifest) if qc_manifest else None

    output.parent.mkdir(parents=True, exist_ok=True)
    locks = acquire_dataset_lock(source)
    try:
        samples = _load_samples(source)
        if not samples:
            raise ValueError("数据集没有有效样本")
        if expected_count is not None and len(samples) != expected_count:
            raise ValueError(
                f"有效样本数 {len(samples)}，预期 {expected_count}"
            )
        dataset_filenames = {sample.paths[0].name for sample in samples}
        if qc_results is not None:
            unknown = sorted(set(qc_results) - dataset_filenames)
            if unknown:
                raise ValueError(
                    f"QC manifest 包含数据集外文件: {', '.join(unknown[:5])}"
                )

        tasks = []
        box_count = 0
        for sample in samples:
            shot_path, _, label_path, _ = sample.paths
            qc = qc_results.get(shot_path.name) if qc_results is not None else None
            if only_suspect and (qc is None or qc["verdict"] != "suspect"):
                continue
            image_width, image_height = validate_png(shot_path)
            results = _prediction_results(
                validate_label(label_path), image_width, image_height
            )
            if qc is not None and any(
                box_index > len(results)
                for box_index in qc["extra"] + qc["bad_edges"]
            ):
                raise ValueError(f"{shot_path.name}: QC 框编号超出标签数量")
            box_count += len(results)
            image_reference = quote(
                shot_path.relative_to(source.parent).as_posix(), safe="/"
            )
            data = {
                "image": f"/data/local-files/?d={image_reference}",
                "filename": shot_path.name,
                "source_shot_sha256": hashlib.sha256(
                    shot_path.read_bytes()
                ).hexdigest(),
                "source_label_sha256": hashlib.sha256(
                    label_path.read_bytes()
                ).hexdigest(),
            }
            if qc_results is not None:
                data.update(
                    {
                        "qc_verdict": qc["verdict"] if qc else "not_listed",
                        "qc_missing": qc["missing"] if qc else 0,
                        "qc_extra": qc["extra"] if qc else [],
                        "qc_bad_edges": qc["bad_edges"] if qc else [],
                        "qc_note": qc["note"] if qc else "",
                        "qc_source": qc["source"] if qc else qc_manifest.name,
                    }
                )
            tasks.append(
                {
                    "data": data,
                    "predictions": [
                        {
                            "model_version": model_version,
                            "result": results,
                        }
                    ],
                }
            )
        if not tasks:
            raise ValueError("没有符合条件的 Label Studio 任务")

        temporary = output.parent / f".{output.name}.{os.getpid()}.tmp"
        try:
            temporary.write_text(
                json.dumps(tasks, ensure_ascii=False, indent=2) + "\n",
                encoding="utf-8",
            )
            temporary.replace(output)
        finally:
            temporary.unlink(missing_ok=True)
    finally:
        release_locks(locks)

    return {
        "status": "exported",
        "source": str(source),
        "output": str(output),
        "datasetSamples": len(samples),
        "tasks": len(tasks),
        "boxes": box_count,
        "modelVersion": model_version,
        "localFilesDocumentRoot": str(source.parent),
        "localFilesStoragePath": str(source / "raw" / "shots"),
        "qcManifest": str(qc_manifest.resolve()) if qc_manifest else None,
        "qcRecords": len(qc_results) if qc_results is not None else 0,
        "qcSuspects": (
            sum(item["verdict"] == "suspect" for item in qc_results.values())
            if qc_results is not None
            else 0
        ),
        "onlySuspect": only_suspect,
    }


def main() -> int:
    parser = argparse.ArgumentParser(
        description="把采集数据集中的 YOLO 标签转换为 Label Studio 预标注任务"
    )
    parser.add_argument("--source", type=Path, default=Path("feed_dataset"))
    parser.add_argument(
        "--out", type=Path, default=Path("label-studio-tasks.json")
    )
    parser.add_argument("--model-version", default="dom-v1")
    parser.add_argument("--expected-count", type=int)
    parser.add_argument("--qc-manifest", type=Path)
    parser.add_argument("--only-suspect", action="store_true")
    parser.add_argument("--force", action="store_true")
    projects = parser.add_mutually_exclusive_group()
    projects.add_argument("--project-id", type=int)
    projects.add_argument("--create-project", metavar="TITLE")
    parser.add_argument("--api-url", default="http://localhost:8081")
    parser.add_argument("--api-key-env", default="LABEL_STUDIO_API_KEY")
    parser.add_argument(
        "--token-type", choices=("personal", "legacy"), default="personal"
    )
    parser.add_argument("--api-timeout", type=int, default=30)
    parser.add_argument("--allow-nonempty-project", action="store_true")
    args = parser.parse_args()
    try:
        api_requested = (
            args.project_id is not None or args.create_project is not None
        )
        api_key = os.environ.get(args.api_key_env, "") if api_requested else ""
        if api_requested and not api_key:
            raise ValueError(
                f"环境变量 {args.api_key_env} 未设置 Label Studio API key"
            )
        report = export_label_studio_tasks(
            args.source,
            args.out,
            model_version=args.model_version,
            expected_count=args.expected_count,
            qc_manifest=args.qc_manifest,
            only_suspect=args.only_suspect,
            force=args.force,
        )
        if api_requested:
            tasks = json.loads(
                Path(report["output"]).read_text(encoding="utf-8")
            )
            report["labelStudio"] = import_label_studio_tasks(
                tasks,
                args.api_url,
                api_key,
                local_files_path=Path(report["localFilesStoragePath"]),
                project_id=args.project_id,
                project_title=args.create_project,
                token_type=args.token_type,
                timeout=args.api_timeout,
                allow_nonempty=args.allow_nonempty_project,
            )
            report["status"] = "imported"
    except (
        FileExistsError,
        json.JSONDecodeError,
        KeyError,
        LabelStudioApiError,
        LockUnavailableError,
        OSError,
        TypeError,
        ValueError,
    ) as error:
        print(
            json.dumps(
                {"status": "error", "error": str(error)}, ensure_ascii=False
            ),
            file=sys.stderr,
        )
        return 2
    print(json.dumps(report, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
