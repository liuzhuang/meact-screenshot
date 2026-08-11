# Codex CLI 标签语义质检

本文说明如何使用 `feed-card-qc` 调用 Codex CLI，对内容卡片审核图执行批量语义质检。命令只判断现有标签是否存在漏框、多框或明显边界错误，不修改截图和标签。

当前实现默认使用 `gpt-5.6-luna`，每批检查 4 张审核图，并发运行 2 个 Codex CLI 进程。

## 一、准备环境

在项目根目录激活虚拟环境并确认命令可用：

```bash
cd <repo-root>/model-training/feed-card
source .venv/bin/activate
python -m pip install -e .

codex --version
codex login status
feed-card-qc --help
```

`feed-card-qc` 复用 Codex CLI 已有的登录状态，不需要在项目中配置 OpenAI API Key。当前脚本使用 `--ignore-user-config` 忽略个人模型配置，但认证信息仍由 Codex CLI 读取。

## 二、输入图片

默认输入目录是：

```text
feed_dataset/review
```

该目录中的图片已经绘制红色标签框，并在每个框左上角标出从 1 开始的编号。Codex CLI 根据这些审核图判断：

- `missing`：应标注但没有红框的卡片数量。
- `extra`：不应存在的红框编号。
- `bad_edges`：边界明显错误的红框编号。
- `verdict`：没有上述问题时为 `ok`，否则为 `suspect`。
- `note`：`suspect` 的中文问题说明。

脚本只扫描输入目录顶层的 `*.png`，不会递归读取子目录。审核图目录不能是符号链接，也不能包含符号链接图片。

## 三、推荐执行命令

### 3.1 先校准 20 张

首次使用新模型、提示词或新数据集时，先处理尚未完成的前 20 张：

```bash
QC_OUT=collection_logs/feed-card-qc-luna-v2

feed-card-qc \
  --review-dir feed_dataset/review \
  --out "$QC_OUT" \
  --model gpt-5.6-luna \
  --expected-count 800 \
  --limit 20 \
  --batch-size 4 \
  --workers 2 \
  --timeout 180 \
  --retries 3 \
  --seed 1
```

`--limit 20` 只限制本次尚未完成的图片，不改变 `--expected-count 800` 对整个输入目录的数量校验。所选图片是按文件名排序后的前 20 张，不是随机样本。

校准结束后检查结果：

```bash
jq . "$QC_OUT/summary.json"
jq '.results[:5]' "$QC_OUT/suspect.json"
jq '.results[:5]' "$QC_OUT/manual-ok-sample.json"
```

### 3.2 完成全部 800 张

校准结果符合预期后，使用相同输出目录并去掉 `--limit`：

```bash
QC_OUT=collection_logs/feed-card-qc-luna-v2

feed-card-qc \
  --review-dir feed_dataset/review \
  --out "$QC_OUT" \
  --model gpt-5.6-luna \
  --expected-count 800 \
  --batch-size 4 \
  --workers 2 \
  --timeout 180 \
  --retries 3 \
  --seed 1
```

脚本会复用满足第五节断点续跑规则的校准结果，只处理剩余图片。同一命令中断后也可以直接重跑。

### 3.3 保留当前 v1 质检目录

当前 800 张数据的原始质检结果保存在 `collection_logs/feed-card-qc-luna`。这些结果生成于可读日志和质检策略指纹加入之前，无法补造历史调用证据，也不会被新版脚本当作有效缓存。

不要把该目录继续作为 `--out`。重新质检相同图片时使用 3.1 或 3.2 中的 v2 输出目录。CLI 默认输出也已改为 `collection_logs/feed-card-qc-luna-v2`，避免无参执行覆盖 v1 证据。

## 四、实际传给 Codex CLI 的命令

`feed-card-qc` 会把审核图目录解析为绝对路径。每批图片对应一次非交互式 Codex CLI 调用，结构如下：

```bash
codex -a never exec \
  --ignore-user-config \
  --ephemeral \
  --model gpt-5.6-luna \
  --sandbox read-only \
  --color never \
  --output-schema /绝对路径/collection_logs/feed-card-qc-luna-v2/output-schema.json \
  --output-last-message /绝对路径/collection_logs/feed-card-qc-luna-v2/.responses/response-<执行ID>-<批次哈希>-<尝试次数>.json \
  --image <repo-root>/model-training/feed-card/feed_dataset/review/<图片1>.png \
  --image <repo-root>/model-training/feed-card/feed_dataset/review/<图片2>.png \
  --image <repo-root>/model-training/feed-card/feed_dataset/review/<图片3>.png \
  --image <repo-root>/model-training/feed-card/feed_dataset/review/<图片4>.png \
  -
```

末尾的 `-` 表示从标准输入读取质检提示词。该底层命令由脚本自动构造，不需要手工执行。

传入 Codex CLI 的是 `feed_dataset/review/*.png` 审核图，不是 `feed_dataset/raw/shots/*.png` 原图。Label Studio 导入流程才使用原图和 YOLO 标签重建可编辑矩形。

参数的安全约束如下：

- `-a never`：不允许交互式审批。
- `--sandbox read-only`：Codex 运行环境只读。
- `--ephemeral`：不保存 Codex 会话。
- `--output-schema`：强制最终结果符合项目定义的 JSON 结构。
- `--output-last-message`：把最终 JSON 写入临时响应文件，校验后删除。

### 4.1 每次 Codex CLI 调用的可读日志

每次实际启动 Codex CLI 都会先创建一份独立的 Markdown 日志。重试也会生成新文件，不会覆盖上一次失败记录：

```text
<输出目录>/codex-cli-logs/<UTC 时间>-<进程 ID>/batch-<批次哈希>-attempt-<尝试次数>.md
```

每份日志按固定标题保存以下内容：

- 开始时间、结束时间、耗时、超时、返回码和异常。
- 附件图片的绝对路径和调用前的 SHA-256。
- 使用 Shell 转义后的完整 Codex CLI 命令。
- 原样传入标准输入的完整质检提示词。
- 原样传给 `--output-schema` 的 JSON Schema 和质检策略 SHA-256。
- `--output-last-message` 生成的原始最终响应。
- 未截断的 stdout 和 stderr。
- 本地结构校验、图片 SHA-256 复检、失败原因和下一次重试等待时间。

脚本先写入命令、提示词和图片信息，再启动 Codex CLI。日志无法创建时不会执行该次调用。调用结束后，无论成功、非零退出、超时还是 JSON 无效，都会补写当时能够取得的原始输出。最终日志写入成功后才删除临时响应文件；如果日志写入失败，响应文件会保留在 `.responses/` 中供人工恢复。

日志中的「Codex CLI 最终响应」是模型原始返回内容；`results/*.json` 是脚本完成结构校验并增加图片哈希、模型和检查时间后的结果。两者可以逐项核对，不能只根据汇总数量判断模型是否正确。

断点续跑命中已有结果时不会启动 Codex CLI，因此也不会生成新的调用日志。每个逐图结果通过 `codexCliLog` 和 `codexCliLogSha256` 指向并校验生成该结果的原始调用日志；`summary.json` 中的 `codexCliLogDirs` 汇总当前全部结果涉及的日志目录，分阶段执行不会丢失前一阶段的日志位置。

该功能无法为已有 v1 结果补造历史日志。旧结果缺少日志来源或质检策略 SHA-256 时不会命中缓存。需要完整审计新一轮质检时，应使用新的 `--out` 目录，避免覆盖 v1 证据。

## 五、断点续跑规则

每张图片的结果保存在 `<输出目录>/results/<文件名>.json`。脚本只有在以下条件都满足时才复用结果：

- `reviewSha256` 等于当前审核图 SHA-256。
- `model` 等于本次 `--model`。
- `qcPolicySha256` 等于当前提示词、JSON Schema、模型和关键 CLI 参数生成的策略 SHA-256。
- `codexCliLog` 指向输出目录内仍然存在的日志，且文件 SHA-256 等于 `codexCliLogSha256`。

因此：

- 命令中断后，使用相同参数重跑即可继续。
- 审核图发生变化时，只重新处理变化的图片。
- 模型名称发生变化时，所有旧结果都会重新处理。
- 提示词、JSON Schema、模型或关键 CLI 参数发生变化时，策略 SHA-256 会变化，旧结果会重新处理。
- 需要保留上一轮证据时，使用新的输出目录。

临时响应文件位于 `<输出目录>/.responses/`。原始内容写入可读日志后，临时响应文件会被删除；日志写入失败时保留该文件。

## 六、输出文件

| 文件 | 内容 |
|---|---|
| `summary.json` | 本轮状态、总数、已处理数量、质检策略 SHA-256、全部日志目录和失败批次数 |
| `results.jsonl` | 全部已完成图片的逐行 JSON 结果 |
| `results/*.json` | 支持断点续跑的逐图结果 |
| `codex-cli-logs/<执行 ID>/*.md` | 每次 Codex CLI 调用的命令、提示词、原始响应、stdout、stderr 和退出状态 |
| `suspect.json` | Codex CLI 判定为 `suspect` 的图片清单 |
| `manual-ok-sample.json` | 从当前 `ok` 结果中固定抽取约 5% 的人工复核清单 |
| `output-schema.json` | Codex 最终响应使用的 JSON Schema |
| `failures.json` | 重试后仍失败的批次；没有失败时不存在 |

逐图结果还包含：

- `reviewSha256`：审核图内容哈希。
- `model`：执行质检的模型。
- `qcPolicySha256`：提示词、JSON Schema、模型和关键 CLI 参数的稳定指纹。
- `codexCliLog`：相对输出目录的原始调用日志路径。
- `codexCliLogSha256`：原始调用日志的内容哈希。
- `checkedAt`：质检完成时间。

## 七、结果检查命令

检查处理状态和数量：

```bash
QC_OUT=collection_logs/feed-card-qc-luna-v2

jq '{status, total, processed, ok, suspect, manualOkSample, failedBatches, qcPolicySha256, codexCliLogDirs}' \
  "$QC_OUT/summary.json"

jq '{count}' "$QC_OUT/suspect.json"
jq '{count, seed, ratio}' "$QC_OUT/manual-ok-sample.json"
wc -l "$QC_OUT/results.jsonl"
```

检查失败批次：

```bash
QC_OUT=collection_logs/feed-card-qc-luna-v2

if [[ -f "$QC_OUT/failures.json" ]]; then
  jq . "$QC_OUT/failures.json"
fi
```

完整执行应同时满足：

- `status` 为 `complete`。
- `processed` 等于 `total`。
- `failedBatches` 为 0。
- `results.jsonl` 行数等于输入图片数量。

## 八、参数说明

| 参数 | 说明 |
|---|---|
| `--review-dir` | 审核图目录，默认 `feed_dataset/review` |
| `--out` | 质检结果目录，默认 `collection_logs/feed-card-qc-luna-v2` |
| `--model` | Codex 视觉模型，默认 `gpt-5.6-luna` |
| `--batch-size` | 每个 Codex CLI 进程附带的图片数，默认 4 |
| `--workers` | 并发 Codex CLI 进程数，默认 2 |
| `--timeout` | 每个批次的超时秒数，默认 180 |
| `--retries` | 每个失败批次的最大尝试次数，默认 3 |
| `--expected-count` | 执行前校验审核图总数 |
| `--limit` | 只处理本次尚未完成的前 N 张，用于校准 |
| `--seed` | `ok` 人工抽样使用的固定随机种子，默认 1 |

`--batch-size 4 --workers 2` 表示最多同时检查 8 张图片。遇到服务限流或超时时，优先降低 `--workers`，再考虑减小 `--batch-size` 或增大 `--timeout`。

## 九、退出状态与质量边界

命令退出状态只表示执行过程是否出现失败批次：

- 返回 0：没有失败批次。
- 返回 1：存在重试后仍失败的批次。
- 返回 2：输入、参数或本地执行错误。

使用 `--limit` 时，即使 `summary.json` 的 `status` 为 `partial`，只要没有失败批次，命令仍可能返回 0。因此不能只根据退出状态判断 800 张是否处理完成。

返回 0 也不表示全部标签正确。`suspect.json` 是模型筛选结果，`manual-ok-sample.json` 用于估计模型对 `ok` 样本的漏检情况，两者仍需人工复核。

当前 v1 结果为：

- 800 张全部完成，失败批次为 0。
- Codex CLI 初筛得到 568 个 `ok` 和 232 个 `suspect`。
- 28 个 `ok` 抽样中人工发现 3 个漏检。
- 最终人工确认问题清单包含 234 张。

因此，当前 232 个 `suspect` 只是模型候选，正式修标应使用 `collection_logs/feed-card-qc-luna/确认问题清单.json`。任务生成和项目导入见[《Label Studio 任务导入》](label-studio-导入.md)，标注提交后的处理见[《Label Studio 标注回流》](label-studio-回流.md)。
