# Label Studio 标注回流

本文说明如何将 Label Studio 中已经提交的人工标注导出、校验并写回 `feed_dataset_v2`。这里的「回流」包括原始 JSON 导出、预览校验、显式应用、审核图重建、排除清单发布和重新质检。任务生成与项目导入见[《Label Studio 任务导入》](label-studio-导入.md)。

执行回流前，目标任务必须全部选择 `corrected` 或 `exclude` 并执行 Submit。正式批次必须导出 Label Studio 原始 JSON，并使用与任务集合一致的期望清单。

在项目根目录激活虚拟环境，并确认回流命令已经安装：

```bash
cd <repo-root>/model-training/feed-card
source .venv/bin/activate
python -m pip install -e .
feed-card-label-studio-merge --help
```

数据准入和人工验证要求见[《评估数据集质检方案》](评估数据集质检方案.md)。

正式回流按以下顺序执行：

1. 完成全部人工标注并导出 Label Studio 原始 JSON。
2. 使用新目录执行预览校验，确认任务集合和处理数量一致。
3. 使用另一个新目录增加 `--apply`，写入标签、审核图和发布清单。
4. 按第 4 节检查应用报告、发布文件、数据集审计和实际审核图。
5. 按第 5 节重新执行全量质检。

## 一、命令边界

`feed-card-label-studio-merge` 默认只校验，不修改数据集。只有显式增加 `--apply` 才会写回 `corrected` 样本。`exclude` 样本保留原四件套，不写空标签，通过 `excluded-v2-manifest.json` 阻止其进入 QC 和训练快照。

命令要求 Label Studio 原始 JSON 导出满足以下条件：

- 任务文件名与 `--expected-manifest` 中的 `results[].filename` 精确一致；
- `data.image` 必须精确指向同一 `data.filename` 对应的 `shots/` 原图；
- `source_shot_sha256` 和 `source_label_sha256` 必须与当前数据集一致；旧项目导出不能覆盖后来更新的同名截图或标签；
- 每个任务只有一份未取消、已经提交的 annotation；
- 每份 annotation 只有一个 `review_status`；
- `corrected` 至少包含一个 `content_block` 矩形；
- 图片与矩形均未旋转，原图尺寸一致，百分比坐标为有限数且没有越界；
- annotation 内的 task/project 必须与外层任务一致；project、task、annotation、标注者和时间字段会写入审计报告。

每次运行都必须使用全新的 `--out` 目录。预览目录生成：

| 文件 | 用途 |
|---|---|
| `merge-report.json` | 记录运行模式、两份必需输入 SHA、可选历史排除清单 SHA、annotation 来源、旧标签 SHA 和新标签 SHA |
| `planned-corrected-manifest.json` | 校验通过但尚未回写的修正集合 |
| `planned-excluded-manifest.json` | 校验通过但尚未发布的本轮排除集合 |
| `planned-excluded-v2-manifest.json` | 校验通过但尚未发布的累计排除集合 |

增加 `--apply` 后，运行目录先保存 `merge-report.json` 和 `backups/`。标签替换、审核图重建和数据集审计成功后，才原子发布以下清单。正式批次必须同时传入 `--qc-review-out`，因此还要求 QC 快照成功；Pilot 可以省略该参数。

| 文件 | 用途 |
|---|---|
| `published/corrected-manifest.json` | 本轮实际回写的样本 |
| `published/excluded-manifest.json` | 本轮人工排除的样本 |
| `published/excluded-v2-manifest.json` | 现有排除清单与本轮排除结果的并集 |

应用失败时，已修改的标签和审核图会从 `backups/` 恢复；本轮创建的 QC 快照和 `published/` 会被删除。恢复或清理也失败时，报告状态为 `recovery_failed`，数据集状态需要人工核对。预览清单不得传给 `feed-card-prepare` 或后续 QC。

## 二、三张样本试运行（Pilot）

Pilot 是正式处理 234 张问题样本前的小规模试运行，主要验证 `feed-card-label-studio-merge` 能否正确读取 Label Studio 导出、完成预览校验、写入临时数据集副本并重建审核图。Pilot 不用于评估模型准确率，也不直接修改正式 `feed_dataset_v2`。

本项目使用以下 3 张微博顶部漏框样本：

```text
collection_logs/label-studio/feed-card-pilot-20260801T113250/pilot-manifest.json
```

对应的 3 个预标注任务已经生成：

```text
collection_logs/label-studio/feed-card-pilot-20260801T113250/pilot-tasks.json
```

Pilot 项目读取 `feed_dataset_v2`，但 Label Studio 仍使用固定的仓库根目录：

```bash
cd /path/to/label-studio

LABEL_STUDIO_LOCAL_FILES_SERVING_ENABLED=true \
LABEL_STUDIO_LOCAL_FILES_DOCUMENT_ROOT=<repo-root>/model-training/feed-card \
poetry run label-studio --port 8081
```

以下命令用于新建 Pilot 项目。现有项目 10 不应重复导入；重新执行前，必须撤销已经暴露的令牌并生成新的 Personal Access Token：

```bash
read -rs "LS_PAT?粘贴新的 Label Studio Personal Access Token: "
echo

LABEL_STUDIO_API_KEY="$LS_PAT" feed-card-label-studio \
  --source feed_dataset_v2 \
  --out collection_logs/label-studio/feed-card-pilot-20260801T113250/pilot-tasks.json \
  --force \
  --expected-count 800 \
  --qc-manifest collection_logs/label-studio/feed-card-pilot-20260801T113250/pilot-manifest.json \
  --only-suspect \
  --api-url http://localhost:8081 \
  --token-type personal \
  --create-project "Feed Card 回写 Pilot 3"

unset LS_PAT
```

在 Label Studio 中逐张补框、选择 `corrected` 并执行 Submit。随后导出原始 JSON，保存为：

```text
collection_logs/label-studio/feed-card-pilot-20260801T113250/annotations.json
```

Pilot 不直接修改正式 `feed_dataset_v2`。先创建临时副本：

```bash
PILOT_WORK_DIR="$(mktemp -d /private/tmp/feed-card-pilot.XXXXXX)"
cp -cR feed_dataset_v2 "$PILOT_WORK_DIR/feed_dataset_v2"
```

先执行预览校验：

```bash
feed-card-label-studio-merge \
  --source "$PILOT_WORK_DIR/feed_dataset_v2" \
  --annotations collection_logs/label-studio/feed-card-pilot-20260801T113250/annotations.json \
  --expected-manifest collection_logs/label-studio/feed-card-pilot-20260801T113250/pilot-manifest.json \
  --out collection_logs/label-studio/feed-card-pilot-20260801T113250-merge-preview
```

预览报告为 `status=validated` 后，使用另一个新目录应用到临时数据集副本：

```bash
feed-card-label-studio-merge \
  --source "$PILOT_WORK_DIR/feed_dataset_v2" \
  --annotations collection_logs/label-studio/feed-card-pilot-20260801T113250/annotations.json \
  --expected-manifest collection_logs/label-studio/feed-card-pilot-20260801T113250/pilot-manifest.json \
  --out collection_logs/label-studio/feed-card-pilot-20260801T113250-merge-apply \
  --apply

feed-card-audit --out "$PILOT_WORK_DIR/feed_dataset_v2"
```

Pilot 通过条件：3 个任务全部进入 `published/corrected-manifest.json`，审核图与人工框一致，`merge-report.json` 为 `status=applied`，数据集审计为 `clean`，正式 `feed_dataset_v2` 没有变化。

结论：三张样本试运行已通过，证明回流命令可以处理本项目的 Label Studio 原始 JSON，并能在临时数据集副本中正确更新标签和审核图。该结论只说明执行流程可用，不代表正式 234 张已经回流或数据准确率已经通过。

## 三、正式 234 张回流

不要复用项目 7（`Feed Card 234 问题修标 v2`）。该项目使用旧标签配置，任务也不具备本轮回写所需的截图与标签 SHA，合并命令会拒绝其导出。

项目 11（`Feed Card 234 正式修标 20260801T130413`）已完成固定根目录迁移：234 个任务的 `data.image` 均以 `/data/local-files/?d=feed_dataset_v2/raw/shots/` 开头，Local Files Storage 仍为 `<repo-root>/model-training/feed-card/feed_dataset_v2/raw/shots`。项目保留 234 条 prediction 和 17 条已提交 annotation，可以继续处理剩余 217 条。

### 3.1 设置本轮目录

恢复当前批次时继续使用原目录，不再执行 `--create-project`，也不重新导入迁移前的 `tasks.json`：

```bash
RUN_ID="20260801T130413"
FORMAL_DIR="collection_logs/label-studio/feed-card-234-$RUN_ID"
PREVIEW_DIR="${FORMAL_DIR}-merge-preview"
APPLY_DIR="${FORMAL_DIR}-merge-apply"
QC_REVIEW_DIR="collection_logs/feed-card-qc-luna-v2-${RUN_ID}-input/review"
QC_RESULT_DIR="collection_logs/feed-card-qc-luna-v2-${RUN_ID}"
```

### 3.2 完成人工标注并导出

迁移前的 `$FORMAL_DIR/tasks.json` 保留为历史输入，其中仍是旧的 `?d=shots/` 地址，不得再次导入。后续只在项目 11 中逐张选择 `corrected` 或 `exclude` 并执行 Submit。全部完成后从项目 11 导出原始 JSON，保存到 `$FORMAL_DIR/annotations.json`。正式批次未全部提交前，不导出用于回流的最终 JSON，也不能把程序生成的候选框批量伪装成人工结果。

### 3.3 执行预览校验

先使用独立的预览目录校验任务集合和处理结果：

```bash
feed-card-label-studio-merge \
  --source feed_dataset_v2 \
  --annotations "$FORMAL_DIR/annotations.json" \
  --expected-manifest collection_logs/feed-card-qc-luna/确认问题清单.json \
  --out "$PREVIEW_DIR"

python3 -m json.tool "$PREVIEW_DIR/merge-report.json"
```

### 3.4 正式应用

预览报告必须同时满足 `status=validated`、`mode=dry-run` 和 `corrected + excluded = expectedTasks = 234`。预览目录只能包含 `planned-*.json` 和 `merge-report.json`，不能出现 `published/`，也不能修改数据集。全部条件满足后，才使用另一个全新目录正式应用：

```bash
feed-card-label-studio-merge \
  --source feed_dataset_v2 \
  --annotations "$FORMAL_DIR/annotations.json" \
  --expected-manifest collection_logs/feed-card-qc-luna/确认问题清单.json \
  --out "$APPLY_DIR" \
  --apply \
  --qc-review-out "$QC_REVIEW_DIR"
```

正式应用成功后，`$APPLY_DIR/merge-report.json` 必须为 `status=applied`，可供下游读取的清单位于 `$APPLY_DIR/published/`。回流命令只复制非排除审核图的实体文件，不创建符号链接。

### 3.5 合并历史排除清单

如果本轮正式应用前已经存在累计排除清单，用以下命令替换上一段应用命令，并输入上一批次的真实路径：

```bash
read -r "PREVIOUS_EXCLUDE_MANIFEST?输入上一批次 published/excluded-v2-manifest.json 的路径: "
test -f "$PREVIOUS_EXCLUDE_MANIFEST"

feed-card-label-studio-merge \
  --source feed_dataset_v2 \
  --annotations "$FORMAL_DIR/annotations.json" \
  --expected-manifest collection_logs/feed-card-qc-luna/确认问题清单.json \
  --out "$APPLY_DIR" \
  --apply \
  --qc-review-out "$QC_REVIEW_DIR" \
  --existing-exclude-manifest "$PREVIOUS_EXCLUDE_MANIFEST"
```

历史排除清单包含本轮 `corrected` 样本时，命令会拒绝执行，不会自动取消排除。若人工决定恢复该样本，应另建一份经过核对的新排除输入清单，删除对应文件名并记录来源与 SHA；不要修改上一批次已经发布的清单。

## 四、验证回流结果

正式回流成功需要同时满足报告、发布清单、数据集审计和审核图检查。只看到命令返回码为 `0`、生成了 `backups/`，或报告处于 `ready`、`failed`、`rolled_back`、`recovery_failed`，都不能判定回流成功。

### 4.1 校验报告与发布文件

使用以下只读脚本检查应用报告、三份发布清单和 QC 输入目录：

```bash
python3 - "$APPLY_DIR" <<'PY'
import json
import sys
from pathlib import Path

run_dir = Path(sys.argv[1])
report = json.loads((run_dir / "merge-report.json").read_text(encoding="utf-8"))

assert report["status"] == "applied", report["status"]
assert report["mode"] == "apply", report["mode"]
assert report["corrected"] + report["excluded"] == report["expectedTasks"]
assert report["datasetAudit"]["status"] == "clean"
assert report["datasetAudit"]["completeSamples"] == report["datasetSamples"]
assert Path(report["publishedManifests"]).is_dir()

qc_input = report["qcInput"]
assert qc_input["excluded"] == report["cumulativeExcluded"]
assert qc_input["expectedCount"] + report["cumulativeExcluded"] == report["datasetSamples"]
review_dir = Path(qc_input["reviewDir"])
assert len(list(review_dir.glob("*.png"))) == qc_input["expectedCount"]

expected_counts = {
    "corrected-manifest.json": report["corrected"],
    "excluded-manifest.json": report["excluded"],
    "excluded-v2-manifest.json": report["cumulativeExcluded"],
}
for filename, expected in expected_counts.items():
    payload = json.loads(
        (run_dir / "published" / filename).read_text(encoding="utf-8")
    )
    assert payload["count"] == len(payload["results"]) == expected

print("回流报告与发布文件校验通过")
PY
```

脚本输出 `回流报告与发布文件校验通过` 后，再独立执行一次数据集审计：

```bash
feed-card-audit --out feed_dataset_v2
```

审计结果必须为 `clean`，完整样本数仍应为 800。

### 4.2 检查实际标签和审核图

从 `published/corrected-manifest.json` 随机选择若干样本，逐项检查：

- `feed_dataset_v2/raw/labels/<样本名>.txt` 与 Label Studio 中提交的矩形一致；
- `feed_dataset_v2/review/<样本名>.png` 的红框位置正确；
- `excluded` 样本仍保留原始四件套，但不出现在本轮 QC 输入目录；
- `backups/` 中存在本轮 `corrected` 样本的旧标签和旧审核图。

以上检查全部通过，才能判定文件回流成功。该结论只证明人工标注已经安全写入数据集，不代表重新质检或独立准确率验证已经通过。

## 五、重新质检

先对修正版数据集执行只读结构审计：

```bash
feed-card-audit --out feed_dataset_v2
```

审计结果为 `clean` 后，从应用报告读取本轮实际数量，并使用本轮全新的 QC 输入和输出目录执行质检，不传 `--limit`：

```bash
MERGE_REPORT="$APPLY_DIR/merge-report.json"
QC_EXPECTED_COUNT="$(python3 -c 'import json, sys; from pathlib import Path; print(json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))["qcInput"]["expectedCount"])' "$MERGE_REPORT")"
test "$QC_EXPECTED_COUNT" -gt 0

feed-card-qc \
  --review-dir "$QC_REVIEW_DIR" \
  --out "$QC_RESULT_DIR" \
  --expected-count "$QC_EXPECTED_COUNT"
```

命令返回码为 `0` 仍不足以证明本轮完成。`summary.json` 还必须同时满足：

- `status` 为 `complete`；
- `processed`、`total` 和从合并报告读取的 `$QC_EXPECTED_COUNT` 相等；
- `failedBatches` 为 `0`；
- 全部 `suspect` 已经人工处理。

首次应用后的任何新修正或新增排除仍在本轮新项目中完成，不重建项目，也不覆盖旧导出。重新导出项目中的全部 234 条任务，保存为 `$FORMAL_DIR/annotations-<新时间标识>.json`；随后为该导出创建新的 `PREVIEW_DIR`、`APPLY_DIR`、`QC_REVIEW_DIR` 和 `QC_RESULT_DIR`，并在应用时传入上一轮发布的 `excluded-v2-manifest.json`。不得复用 v1 或上一轮 v2 目录；QC 缓存只比较审核图 SHA 和模型，复用旧目录会让未修改但曾被漏检的样本继续命中旧缓存。

## 六、当前结论

- 三张样本试运行已经通过，`feed-card-label-studio-merge` 可以用于本项目的标注回流。
- 正式项目 11 包含 234 个任务和 234 条 prediction，已有 17 条 annotation，剩余 217 条仍需人工处理。
- 正式 234 张尚未执行 `--apply`，也未完成新一轮全量质检。只有第 4 节的回流验证和第 5 节的重新质检全部通过后，才能判定正式批次完成。
