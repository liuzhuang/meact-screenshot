# 增量数据采集、Codex CLI 质检与数据集划分技术方案

> 状态：部分实现；三站采集接入已完成，批次报告、合格配额和稳定划分清单仍待实现
>
> 日期：2026 年 8 月 3 日
>
> 适用范围：现有 X、微博数据，以及知乎、Reddit、Product Hunt 单栏内容列表站点
>
> 不包含：模型训练参数、模型导出、App 端集成和正式模型精度验收

## 一、结论

本方案采用「版本化原始数据 + 批次级质检 + 累计排除清单 + 稳定来源分组」：

1. 已发布模型使用过的数据集和 train/val 分区保持不变。新增样本只增加新的来源组，不重新随机分配旧来源组。
2. 每次采集使用唯一批次标识，按「站点 × 窗口宽度 × 缩放 × 主题」记录目标和合格数量。停止采集以质检后的合格配额为准，不以原始截图数或采集命令返回码为准。
3. `feed-card-audit` 先排除残缺、损坏和重复等结构问题；Codex CLI 再检查漏框、多框和明显边界错误。两者解决的问题不同，不能互相替代。
4. Codex CLI 判定为 `suspect` 的样本立即停止进入训练候选，但 `suspect` 不是最终事实。人工确认错误后才进入正式排除清单；人工确认是误报时恢复为可用样本。
5. Codex CLI 判定为 `ok` 也不等于标签正确。每个批次必须复核固定抽样；新站点在扩量前还要人工检查至少 60 张自动标签样本。
6. 排除只作用于派生训练快照，不删除原始截图、元数据、标签、审核图和质检证据。修正后的样本重新质检通过后，可以在后续版本恢复使用。
7. train/val 仍按来源分组，验证集来源声明为 `dom_holdout`，只用于训练监控。正式精度继续使用单独的 `manual_independent` 人工验证集。

本文不新增一套平行采集系统，不引入数据库，也不改变训练和导出入口。需要实现的最小改动集中在现有采集器、质检产物汇总和预处理划分三个位置。

## 二、目标与边界

### 2.1 目标

- 支持同一站点补充新 URL、新页面类型和新环境组合。
- 支持新站点先小批验证，再按合格配额扩量。
- 保证每个新增样本可追溯到 URL 清单、采集参数、结构审计、Codex CLI 调用和人工处置。
- 自动生成与 `feed-card-prepare --exclude-manifest` 兼容的累计排除清单。
- 新增数据后保持旧 train/val 来源组不变，避免模型回归基线因重新切分而变化。
- 生成不可覆盖、可复现的训练快照，并记录全部关键输入的 SHA-256。

### 2.2 不解决的问题

- 不让 Codex CLI 自动修改 YOLO 坐标。质检只做判断，修标仍通过现有 Label Studio 流程完成。
- 不把 DOM 自动标签当作正式人工真值。
- 不规定增量训练、全量微调或从基础模型重训的选择。三种训练方式都应读取同一个已冻结训练快照。
- 不承诺未采集、未评估的新站点可以直接被现有模型支持。
- 不把排除困难样本当作修复站点规则的替代方案。重复出现同类错误时，应先修改 DOM 提取规则，再重新采集。

## 三、现状与缺口

截至 2026 年 8 月 2 日，仓库已有能力如下。

| 环节 | 已有能力 | 当前缺口 |
|---|---|---|
| 单批采集 | `feed-card-collect` 支持五站 hostname、同 batch 断点补量、环境校验、跨 batch 截图 SHA 去重和数据集锁 | 尚未按质检与人工处置结果计算最终合格配额 |
| 矩阵采集 | `feed-card-collect-matrix` 从 URL 清单派生站点，可重跑并跳过已完成组合 | 仍固定使用 24 个基础环境组合，缩放与主题需要人工切换 |
| 结构审计 | `feed-card-audit` 检查四件套、哈希、标签格式和重复截图；`--apply` 只隔离，不删除 | 只能证明结构正确，不能证明标签语义正确 |
| Codex CLI 质检 | `feed-card-qc` 支持 JSON Schema、重试、逐图缓存、策略指纹和可读调用日志 | 只生成 `suspect.json`，不会执行人工处置或发布正式排除清单 |
| 训练快照 | `feed-card-prepare` 支持排除清单、来源 URL 分组、分层 train/val 和不可覆盖输出 | 输入样本变化后会重新计算全部来源分区，旧样本可能换区 |
| 合格配额 | 采集器能统计结构有效配额 | 尚无读取 QC、人工处置和累计排除结果的合格配额报告 |

当前 800 张 v1 数据也说明 Codex CLI 不能独立承担最终判断：模型初筛为 568 个 `ok`、232 个 `suspect`；人工确认后，正式问题清单为 234 张，其中包含 1 个 `suspect` 误报和 3 个 `ok` 漏检。现有完整 v1 运行没有新版 `qcPolicySha256` 和 `codex-cli-logs` 证据；新版日志能力已有代码和测试，但尚未完成一次真实全量运行。因此，下一轮增量数据应作为新版审计产物的首次正式验证，不能把源码存在写成运行已经完成。

已知的排除版派生快照 `feed_train_without_suspect` 使用 800 张来源数据和 234 张排除清单，得到 453 张 train、113 张 val。它可以作为流程证据，但实际增量基线必须选择「当前已发布模型真正使用的训练快照」，不能仅根据目录名推断。

## 四、总体处理顺序

```mermaid
flowchart LR
    A["冻结基线与批次定义"] --> B["增量采集"]
    B --> C["结构审计"]
    C -->|"通过"| D["Codex CLI 全量质检"]
    C -->|"未通过"| C1["隔离、修复或补采"]
    D -->|"完整"| E["人工处置 suspect 与抽检 ok"]
    D -->|"失败或不完整"| D1["重试或停止批次"]
    E -->|"通过"| F["发布累计排除清单"]
    E -->|"发现系统性错误"| E1["修正提取规则并重采"]
    F --> G["更新稳定划分清单"]
    G --> H["生成不可变训练快照"]
```

执行顺序必须固定为：

1. 采集并保存批次证据。
2. 完成结构审计。
3. 对批次全部审核图执行 Codex CLI 质检。
4. 处理全部 `suspect`，并复核固定的 `ok` 抽样。
5. 发布累计排除清单和合格配额报告。
6. 先过滤排除项，再按稳定来源组划分 train/val。
7. 生成新的训练快照。

任何一步未通过时，后续步骤不得把该批次标记为可训练。

## 五、数据版本与产物

### 5.1 目录职责

继续复用当前目录形态，只增加必要的批次证据和划分清单：

```text
feed_dataset/                              # 已冻结的 v1 原始证据
feed_dataset_v2/                           # 当前可写的数据版本
  raw/shots/
  raw/labels/
  review/
  rejected/

collection_logs/incremental/<batch-id>/
  collection.log                           # 采集 stdout、stderr 和返回状态
  batch-report.json                        # 本批输入、参数和各阶段状态
  audit.json                               # 结构审计报告
  qc-input/review/                         # 本批审核图实体文件，不使用符号链接
  qc/                                      # feed-card-qc 原生输出
  disposition.json                         # suspect 和抽检 ok 的人工处置
  excluded-manifest.json                   # 本批正式排除项
  accepted-quota-report.json               # 质检后的环境配额

collection_logs/dataset-v2/
  excluded-v2-manifest.json                # 当前数据版本的累计排除清单
  freeze-manifest.json                     # 数据版本冻结证据

feed_train_v2-<revision>/                   # 新的不可变训练快照
  images/{train,val}/
  labels/{train,val}/
  splits/
  split-manifest.json                      # 来源组到 train/val 的稳定分配
  data.yaml
  data_*.yaml
  prepare-report.json
```

`feed_dataset_v2` 的目录名不等于数据格式版本 2。当前 `.feed-card-dataset.json` 仍声明格式版本 1，因此是否冻结不能依赖目录名或 Git 状态，必须由独立 `freeze-manifest.json` 记录。冻结后的数据目录不再追加；下一轮先创建新的工作版本。

### 5.2 批次标识

批次标识同时出现在命令、文件名和报告中，格式固定为：

```text
<purpose>-<revision>_w<width>_zoom<zoom>_<theme>
```

示例：

```text
zhihu-r01_w1512_zoom100_light
```

约束如下：

- `<purpose>-<revision>` 只使用小写字母、数字和连字符。
- `_w<width>_zoom<zoom>_<theme>` 必须位于末尾，以满足当前 `feed-card-prepare` 的文件名解析规则。
- 同一环境断点续采必须复用完全相同的 batch、seed、URL 清单和环境参数。
- 环境、URL 清单或提取规则发生变化时创建新 batch，不复用旧名称。

### 5.3 `batch-report.json`

批次报告只汇总已有产物，不复制大段 Codex CLI 原始输出。建议结构如下：

```json
{
  "schemaVersion": 1,
  "batchId": "zhihu-r01_w1512_zoom100_light",
  "datasetVersion": "feed_dataset_v2",
  "site": "zhihu",
  "urlsFile": "collection_inputs/zhihu-r01.txt",
  "urlsSha256": "<sha256>",
  "collector": {
    "seed": 1,
    "expectedEnvironment": {
      "width": 1512,
      "height": 855,
      "zoom": 100,
      "theme": "light"
    },
    "targetPerSite": 35,
    "log": "collection.log",
    "exitCode": 0
  },
  "audit": {
    "report": "audit.json",
    "sha256": "<sha256>",
    "status": "clean"
  },
  "qc": {
    "summary": "qc/summary.json",
    "summarySha256": "<sha256>",
    "qcPolicySha256": "<sha256>",
    "status": "complete"
  },
  "disposition": {
    "report": "disposition.json",
    "sha256": "<sha256>",
    "pending": 0
  },
  "acceptedQuota": {
    "report": "accepted-quota-report.json",
    "sha256": "<sha256>",
    "trainingReady": true
  }
}
```

不得把登录令牌、Cookie、Codex 认证信息或其他凭据写入批次报告、命令参数和日志。

## 六、增量数据采集

### 6.1 采集输入

每个批次使用单独、不可修改的 URL 清单。清单必须满足：

- URL 使用 HTTPS。
- hostname 已进入项目支持站点表。
- 没有完全重复 URL。
- 新批次优先使用未进入当前训练快照的新来源。
- 同一内容的不同追踪参数不应被当作不同来源；来源规范化规则见第八节。
- URL 清单发布后保存 SHA-256。需要增删 URL 时创建新清单和新 batch。

### 6.2 复用现有采集器

五个站点都可以按单组合增量采集。`--target-per-site` 对本次 URL 清单中的每个站点使用相同目标，不再要求固定包含 X 和微博：

```bash
source .venv/bin/activate

mkdir -p collection_logs/incremental/increment-v2_w1512_zoom100_light
set -o pipefail
feed-card-collect \
  --urls urls-v2-increment.txt \
  --out feed_dataset_v2 \
  --batch increment-v2_w1512_zoom100_light \
  --display main \
  --window-width 1512 \
  --window-height 855 \
  --samples-per-url 4 \
  --target-per-site 35 \
  --expect-zoom 100 \
  --expect-theme light \
  2>&1 | tee collection_logs/incremental/increment-v2_w1512_zoom100_light/collection.log
```

`--samples-per-url` 是每个 URL 的尝试上限，不是成功数量。`--target-per-site` 才是同一 batch 从磁盘续算的结构有效目标。命令重跑时，采集器会跳过已达标站点并只补缺口。

先用每站一个列表页做当前环境的最小试采，产物写入独立目录：

```bash
feed-card-collect \
  --urls urls-new-sites-pilot.txt \
  --out feed_dataset_new_sites_smoke \
  --batch newsites-pilot_w1728_zoom100_light \
  --display main \
  --window-width 1728 \
  --window-height 988 \
  --samples-per-url 1 \
  --target-per-site 1 \
  --expect-zoom 100 \
  --expect-theme light
```

`feed-card-collect-matrix` 复用固定的 24 个基础环境组合，并按 URL 清单派生站点：

```bash
feed-card-collect-matrix \
  --urls urls-new-sites.txt \
  --out feed_dataset_new_sites \
  --dry-run
```

矩阵仍使用固定 24 组 batch，但会从 URL 清单派生站点并只计算这些站点的缺口。

环境试运行使用独立输出目录和统一单站配额：

```bash
feed-card-collect-matrix \
  --urls urls-new-sites.txt \
  --out feed_dataset_new_sites_pilot \
  --target-per-site 1
```

### 6.3 新站点的最小接入范围

知乎、Reddit、Product Hunt 不能只增加图片文件。本轮已经完成以下采集接入：

1. 在现有共享站点表中增加 hostname 到站点名的映射。
2. 在 `dom_extractor.js` 中增加该站点的内容卡片选择器和排除规则。
3. 将采集器和矩阵入口中写死的 `x|weibo`、`{"x", "weibo"}` 改为从支持站点表或本次 URL 清单派生。
4. 保留 `--target-per-site` 的简单含义：对本次 URL 清单中的每个站点使用相同目标。
5. 知乎、Reddit 详情页需要单卡时，由 `min_cards_for_url` 识别；Product Hunt 首版只采 topic 列表。
6. 矩阵入口从 URL 清单派生站点；单张采集、锁、截图去重、标签生成和审核图生成继续复用现有实现。
7. `feed-card-prepare` 继续使用同一站点表校验 hostname 和文件名前缀，避免采集与预处理支持范围不一致。

不为每个站点复制一套采集器，也不引入插件系统。当前站点数量较少，共享站点定义已经足够。

截至 2026-08-03，`feed_dataset_new_sites_smoke` 已生成三站各 1 张的 1728×988、100%、浅色真实样本；四件套结构审计为 `clean`，审核图已逐张确认。修复 Reddit 广告选择器前的旧样本已隔离并保留处置原因。该目录只验证当前环境闭环，不计入正式训练配额；正式 `feed_dataset_new_sites` 尚未开始采集。本轮新站点命令不得把 `--out` 指向现有 X、微博数据目录。

### 6.4 新站点的采集阶段

新站点分两步采集。

#### 第一步：环境试运行

- 覆盖 4 个窗口宽度、3 个缩放档位和 2 个主题，共 24 个环境组合。
- 每个组合为每个新站点先取得 1 张结构有效样本，即每站 24 张、三站共 72 张。
- 使用多个 URL 和主要页面类型，不能全部来自一个账号或一个信息流入口。
- 72 张全部人工查看标签语义。
- 任一张出现语义错误时，不开始扩量。先修正共享 DOM 规则，再用新 batch 重新执行试运行。

#### 第二步：按合格配额扩量

新站点没有历史数据时，默认先采用当前 v1 的单站点覆盖作为初始目标。每个窗口宽度的目标如下：

| 缩放 | 主题 | 合格样本目标 |
|---:|---|---:|
| 100% | 浅色 | 35 张 |
| 100% | 深色 | 35 张 |
| 90% | 浅色 | 8 张 |
| 90% | 深色 | 7 张 |
| 110% | 浅色 | 7 张 |
| 110% | 深色 | 8 张 |

每个窗口宽度合计 100 张，4 个窗口宽度合计 400 张/站点。该数量是首版覆盖目标，不是长期固定常数。后续是否继续增加，应根据站点分组指标、错误类型和页面样式缺口决定。

### 6.5 结构审计

每个采集批次完成后先执行只读审计：

```bash
feed-card-audit --out feed_dataset_v2
```

通过条件：

- `status` 为 `clean`。
- `remaining` 为 0。
- 四件套完整。
- 截图、元数据和标签校验通过。
- 没有未处理的重复截图或标签冲突。

只有在审计报告已经人工确认、且当前数据版本尚未冻结时，才使用隔离模式：

```bash
feed-card-audit --out feed_dataset_v2 --apply
feed-card-audit --out feed_dataset_v2
```

`--apply` 把可安全处理的异常样本移到 `rejected/`，不删除文件。结构审计通过只表示文件关系和格式正确，不表示红框语义正确。

## 七、Codex CLI 质检与异常排除

### 7.1 质检输入

Codex CLI 检查 `review/*.png` 审核图，不读取原图，也不修改标签。当前 `feed-card-qc` 扫描输入目录顶层全部 PNG，因此增量批次应创建独立输入目录，只放本批审核图实体文件；不能使用符号链接。

质检输入必须记录：

- 文件名清单。
- 每张审核图的 SHA-256。
- 输入总数。
- 来源 batch。
- 对应数据版本。

同一批次的文件发生变化时必须重建输入。模型、提示词、JSON Schema 或关键 CLI 参数发生变化时，必须使用新的 QC 输出目录。命令中断但策略和图片均未变化时，可以复用同一目录断点续跑。

### 7.2 首次校准

每个新站点、模型版本或质检策略首次使用时，先建立独立的 20 张校准目录，覆盖主要页面类型、宽度、主题、正常样本和已知困难样式。该目录只放选定的 20 张审核图实体文件。

当前命令形态如下：

```bash
QC_CALIBRATION_DIR=collection_logs/qc-calibration/zhihu-v1/review
QC_CALIBRATION_OUT=collection_logs/qc-calibration/zhihu-v1/result

feed-card-qc \
  --review-dir "$QC_CALIBRATION_DIR" \
  --out "$QC_CALIBRATION_OUT" \
  --model gpt-5.6-luna \
  --expected-count 20 \
  --batch-size 4 \
  --workers 2 \
  --timeout 180 \
  --retries 3 \
  --seed 1
```

人工逐张核对这 20 张的输出。出现稳定漏检、错误规则理解或站点特有误判时，先修改提示词或人工处置规则，并使用新输出目录重新校准。

`--limit 20` 只会选择完整输入目录中按文件名排序后的前 20 张，不是随机或分层样本。它可以用于同一批次的执行快检，但不能替代上述固定校准集。

### 7.3 全量质检

校准通过后，为本批建立独立 QC 输入并执行全量检查：

```bash
QC_BATCH=increment-v2_w1512_zoom100_light
QC_REVIEW_DIR="collection_logs/incremental/$QC_BATCH/qc-input/review"
QC_OUT="collection_logs/incremental/$QC_BATCH/qc"

mkdir -p "$QC_REVIEW_DIR"
cp feed_dataset_v2/review/x_"$QC_BATCH"_*.png "$QC_REVIEW_DIR"/
cp feed_dataset_v2/review/weibo_"$QC_BATCH"_*.png "$QC_REVIEW_DIR"/
QC_COUNT=$(find "$QC_REVIEW_DIR" -maxdepth 1 -type f -name '*.png' | wc -l | tr -d ' ')

feed-card-qc \
  --review-dir "$QC_REVIEW_DIR" \
  --out "$QC_OUT" \
  --model gpt-5.6-luna \
  --expected-count "$QC_COUNT" \
  --batch-size 4 \
  --workers 2 \
  --timeout 180 \
  --retries 3 \
  --seed 1
```

示例把本批 X、微博审核图复制为实体文件，并从输入目录计算 `QC_COUNT`。新站点批次改用对应站点前缀。

完整执行必须同时满足：

```bash
jq '{status, total, processed, ok, suspect, manualOkSample, failedBatches, qcPolicySha256, codexCliLogDirs}' \
  "$QC_OUT/summary.json"

wc -l "$QC_OUT/results.jsonl"
```

- `status` 为 `complete`。
- `processed` 等于 `total`。
- `failedBatches` 为 0。
- `results.jsonl` 行数等于输入图片数。
- 每个逐图结果的 `reviewSha256`、`qcPolicySha256`、`codexCliLog` 和 `codexCliLogSha256` 有效。

返回码为 0 只说明没有失败批次。使用 `--limit` 时，`status` 仍可能是 `partial`；全量运行中存在 `suspect` 也可能返回 0。

### 7.4 处置状态

每张样本最终处于以下一种状态：

| QC 结果 | 人工结果 | 训练状态 | 处理方式 |
|---|---|---|---|
| `ok` | 未抽中 | 候选可用 | 仅在本批 `ok` 抽检通过后计入合格配额 |
| `ok` | 抽检正确 | 可用 | 记录人工确认和审核图 SHA |
| `ok` | 抽检发现错误 | 整批暂停 | 修正规则或标签，扩大复核范围并重新质检 |
| `suspect` | 待处理 | 暂不可用 | 不计入合格配额，不进入正式训练快照 |
| `suspect` | 确认误报 | 可用 | 在 `disposition.json` 中记录人工确认 |
| `suspect` | 确认错误、暂不修正 | 排除 | 写入本批和累计排除清单 |
| `suspect` | 已修正 | 待重新质检 | 审核图 SHA 变化后重新运行 QC，通过后才恢复 |
| 调用失败或无结果 | 无 | 阻断 | 重试；不能把失败样本当作 `ok` 或直接忽略 |

当前 `manual-ok-sample.json` 按固定 seed 从 `ok` 中抽取约 5%。每批必须完成该清单的人工复核；估算假阴性率高于 5% 时，本批不能进入训练。新站点前 60 张执行全量人工复核，不以 5% 抽样替代。

### 7.5 正式排除清单

`suspect.json` 可以用于临时阻止疑似样本进入实验快照，但不能直接作为正式排除事实。正式清单由 `disposition.json` 生成，并保持与当前 `feed-card-prepare --exclude-manifest` 兼容：

```json
{
  "schemaVersion": 1,
  "datasetVersion": "feed_dataset_v2",
  "generatedAt": "2026-08-02T12:00:00+08:00",
  "inputs": [
    {
      "path": "collection_logs/incremental/<batch-id>/qc/suspect.json",
      "sha256": "<sha256>"
    }
  ],
  "results": [
    {
      "filename": "zhihu_zhihu-r01_w1512_zoom100_light_00001.png",
      "reason": "missing_content_card",
      "source": "codex_suspect_human_confirmed",
      "reviewSha256": "<sha256>",
      "batchId": "zhihu-r01_w1512_zoom100_light"
    }
  ]
}
```

预处理器只要求顶层 `results` 数组和每项的 `filename`，额外字段用于审计。正式发布前必须检查：

- 文件名只包含 basename，不包含目录。
- 后缀为 `.png`。
- 没有重复文件名。
- 每个文件都属于当前数据版本。
- 本批清单与历史累计清单合并时没有相互矛盾的处置。

修正样本从下一版累计排除清单中移除时，不删除旧记录。`disposition.json` 应保留旧标签 SHA、新标签 SHA、审核图 SHA、修正来源和重新质检结果。

### 7.6 合格配额

采集器现有配额只统计结构有效样本。正式停止采集前需要新增 `accepted-quota-report.json`，按「站点 × 窗口宽度 × 缩放 × 主题」至少输出：

```json
{
  "site": "zhihu",
  "width": 1512,
  "zoom": 100,
  "theme": "light",
  "target": 35,
  "structuralValid": 38,
  "excluded": 2,
  "pending": 1,
  "accepted": 35,
  "missing": 0
}
```

计算规则：

```text
accepted = 通过本批 QC 闸门的 ok + 人工确认可用的 suspect + 修正后重新质检通过的样本
missing = max(target - accepted, 0)
```

`pending`、调用失败和未经处置的 `suspect` 均不能计入 `accepted`。全部目标组合 `missing = 0` 且没有未处理系统性问题时，`trainingReady` 才能为 `true`。

## 八、稳定的数据集划分

### 8.1 为什么不能每次重新随机切分

当前 `feed-card-prepare` 会在过滤排除样本后，根据全部剩余来源重新选择约 20% 的来源进入 val。相同输入和 seed 可以复现；但新增 URL、移除异常样本或修正排除清单后，候选集合发生变化，旧来源可能从 train 移到 val，或从 val 移到 train。

这会产生三个问题：

- 新旧模型的 val 指标不再来自同一批样本，回归比较失去稳定基线。
- 已经参与训练的内容可能在下一版进入 val，形成数据泄漏。
- 每次数据变化都需要重新解释指标变化来自模型还是划分变化。

因此，增量版本必须冻结旧来源组，只为第一次出现的新来源组分配分区。

### 8.2 来源组定义

第一版继续复用当前 `source_key` 思路：同一站点的规范化 `requestedUrl` 属于同一来源组。规范化规则必须带版本号，并固定以下行为：

- hostname 映射为项目站点名。
- 删除 URL fragment。
- 去除明确的追踪参数，例如 `utm_*`。
- 保留会改变页面内容的查询参数。
- 去除无意义的尾部斜杠差异。
- 同一来源在不同宽度、缩放和主题下的截图仍属于同一组。
- 修标版本、审核图和其他派生文件跟随原样本来源组。

无限信息流的同一入口可能在不同时间显示不同内容。采集器尚未记录稳定的 collection session ID，因此第一版采取保守规则：相同规范化入口 URL 仍放在同一组，宁可减少可用 val 来源，也不允许相邻滚动截图跨区。后续只有在元数据明确增加 session ID 后，才升级来源分组策略；策略升级必须创建新的 `groupingPolicyVersion`。

### 8.3 `split-manifest.json`

训练快照新增不可变划分清单：

```json
{
  "schemaVersion": 1,
  "groupingPolicyVersion": "requested-url-v1",
  "seed": 1,
  "valRatio": 0.2,
  "baseSnapshot": "feed_train_v1-published",
  "baseSplitManifestSha256": "<sha256-or-null>",
  "assignments": [
    {
      "groupId": "x:https://x/author/status/123",
      "site": "x",
      "split": "train",
      "firstSeenDatasetVersion": "feed_dataset"
    },
    {
      "groupId": "zhihu:https://zhihu/question/123",
      "site": "zhihu",
      "split": "val",
      "firstSeenDatasetVersion": "feed_dataset_v2"
    }
  ]
}
```

执行规则：

1. 先读取上一个已发布快照的划分清单。
2. 已存在的 group ID 必须保持原分区。
3. 新样本命中已有 group ID 时，直接继承该分区。
4. 只对新 group ID 计算 train/val。
5. 对一个新站点的首批来源，可以复用当前按站点选择 val 来源的算法。
6. 对已有站点的新增来源，只在新来源中选择 val 候选；选择结果应使每个「站点 × 窗口宽度」同时存在 train 和 val，并让样本比例尽量接近 80%/20%。
7. 多个可行结果得分相同时，按固定 seed 和排序后的 group ID 决定，保证重复执行得到相同结果。
8. 无法在不移动旧组的情况下满足覆盖要求时，命令失败并报告缺少的来源类型；处理方式是补采新的独立来源，不移动旧组。

当前训练快照没有 `split-manifest.json`。首次启用时需要一次性从「实际已发布模型使用的快照」反向生成基线清单：读取 `images/train`、`images/val` 中的样本 stem，再回到来源数据读取元数据并恢复 group ID。若同一 group ID 已经同时出现在 train 和 val，迁移必须失败并人工处理，不能静默选择一边。

### 8.4 预处理顺序

新版本预处理固定采用以下顺序：

```text
校验全部来源四件套
→ 读取累计排除清单
→ 过滤排除样本
→ 计算规范化来源组
→ 读取并扩展旧划分清单
→ 生成 1344×800 图片和标签
→ 生成分组 val 清单
→ 写 prepare-report.json 和 split-manifest.json
→ 原子发布新训练快照
```

排除必须发生在划分前。已经排除但未来修正恢复的样本仍按来源组继承原分区。

拟在现有 `feed-card-prepare` 上增加一个基线划分参数，命令形态如下。该参数当前尚未实现，不能直接执行：

```bash
feed-card-prepare \
  --source feed_dataset_v2 \
  --out feed_train_v2-20260802 \
  --exclude-manifest collection_logs/dataset-v2/excluded-v2-manifest.json \
  --base-split-manifest feed_train_v1-published/split-manifest.json \
  --val-ratio 0.2 \
  --seed 1
```

`feed-card-prepare` 继续拒绝覆盖已存在目录，并在目标目录中写出本轮扩展后的 `split-manifest.json`。不需要单独引入长期运行的划分服务。

### 8.5 train、val 与正式验证集

| 集合 | 标签来源 | 用途 | 是否允许调参 |
|---|---|---|---|
| train | DOM 自动标签、人工修正后的可用标签 | 模型训练 | 是 |
| val | 按来源组隔离的 DOM 标签，`validationProvenance: dom_holdout` | early stopping、模型选择、站点和环境分组诊断 | 是 |
| 独立验证集 | 不看 DOM 预标注的人工独立标签，`validationProvenance: manual_independent` | 最终精度验收 | 否 |

自动标签数据中再切一个 test，仍然不能替代 `manual_independent`。新增站点进入支持范围时，独立人工验证集也必须增加该站点且与 train、val 的 URL 和采集 session 不相交。

## 九、冻结和版本发布

### 9.1 数据版本冻结

全部批次通过后生成 `freeze-manifest.json`，至少记录：

- 数据集根目录和 marker 格式版本。
- 来源样本数。
- 累计排除样本数。
- 合格样本数。
- 每个批次报告的路径和 SHA-256。
- 累计排除清单 SHA-256。
- QC summary 和 `qcPolicySha256`。
- 合格配额报告 SHA-256。
- 冻结时间。

冻结后不在该目录继续采集、隔离或修标。发现问题时创建下一个数据版本，并保留旧版本用于复现已发布模型。

### 9.2 训练快照发布条件

新训练快照必须同时满足：

- `sourceSamples - excludedSamples = train + val`。
- 累计排除清单没有重复、未知或路径型文件名。
- 每个来源组只属于一个分区。
- 基线划分清单中的旧 group ID 分区没有变化。
- 每个「站点 × 窗口宽度」同时包含 train 和 val。
- `validationProvenance` 为 `dom_holdout`。
- `prepare-report.json` 记录排除清单、分层数量和尺度统计。
- 输出目录为新目录，未覆盖历史快照。

训练任务还应记录数据冻结清单 SHA、排除清单 SHA、划分清单 SHA 和训练代码版本。这样无论采用增量训练还是从基础模型重训，数据输入都保持一致。

## 十、失败恢复与重试

| 场景 | 处理方式 |
|---|---|
| 采集中断 | 使用相同 batch、seed、URL 清单和环境参数重跑，只补同 batch 的结构配额缺口 |
| 采集返回 1 | 检查最终 `siteTargets`、拒收原因和磁盘有效配额，不能仅根据返回码判断是否完成 |
| 结构审计失败 | 在可写数据版本中预览后隔离或修复，再重新审计 |
| QC 部分失败 | 保留成功逐图缓存和日志，使用相同策略重跑失败批次 |
| QC 策略变化 | 新建 QC 输出目录，禁止把旧策略结果混入新报告 |
| `suspect` 未处理 | 批次保持 `trainingReady=false`，不计入合格配额 |
| `ok` 抽检漏检超标 | 暂停整个批次，修正提取或质检规则后扩大检查并重新运行 |
| 排除清单发布错误 | 不生成训练快照；修正并发布新清单，旧清单保留为历史证据 |
| 稳定划分无可行解 | 补充新的独立来源；不得移动旧 train/val 组 |
| 预处理失败 | 删除未发布的临时目录后重跑；历史训练快照不受影响 |

## 十一、质量闸门

| 阶段 | 通过条件 | 未通过时的动作 |
|---|---|---|
| 新站点接入 | hostname、DOM 选择器、配额统计和预处理站点校验使用同一支持范围 | 不开始正式采集 |
| 环境试运行 | 每个新站点覆盖 24 个环境组合；三站 72 张新自动标签全部人工确认正确 | 修正 DOM 规则并用新 batch 重试 |
| 结构审计 | `status=clean`、`remaining=0` | 隔离、修复或补采 |
| Codex CLI 完整性 | `status=complete`、`processed=total`、`failedBatches=0`，逐图日志和 SHA 可验证 | 继续重试或新建 QC 运行 |
| 人工处置 | 全部 `suspect` 已处理；`ok` 固定抽样已完成；假阴性率不高于 5% | 扩大复核，必要时修改规则 |
| 合格配额 | 全部目标组合 `missing=0`、`pending=0`、`trainingReady=true` | 只按缺口补采 |
| 累计排除 | 正式清单与当前数据版本一致，无重复、未知和冲突项 | 不冻结数据版本 |
| 稳定划分 | 旧组不移动、同组不跨区、每个站点和宽度都有 train/val | 补充独立来源或修复划分输入 |
| 训练快照 | 数量守恒、输入 SHA 完整、输出目录不可覆盖 | 不启动训练 |
| 正式验收 | 使用独立人工验证集，且新站点已纳入覆盖 | 不发布跨站精度结论 |

## 十二、最小实现顺序

1. **泛化现有站点定义（已完成）**：增加知乎、Reddit、Product Hunt 域名和 DOM 选择器，把采集器、矩阵和预处理器中的固定站点范围改为共享站点表与 URL 清单派生。
2. **保存批次报告**：为单批采集保存完整日志和结构化最终报告；矩阵继续复用现有日志能力。
3. **生成质检处置和合格配额**：读取 `summary.json`、`suspect.json`、逐图结果、人工处置和累计排除清单，生成 `excluded-manifest.json` 与 `accepted-quota-report.json`。
4. **增加稳定划分清单**：一次性迁移已发布快照的来源组分区；扩展 `feed-card-prepare`，只为新来源组分配分区并写出 `split-manifest.json`。
5. **执行端到端试运行**：先用 2 至 5 个样本验证新增产物，再执行新站点 24 个环境组合和 60 张人工检查，不直接开始大批采集。

不需要先修改模型训练、导出或 meact-screenshot 集成代码。只有数据版本通过本方案全部闸门后，才进入模型训练方案。

## 十三、相关文档与代码

- [Codex CLI 标签语义质检](codexcli质检.md)
- [数据集质检方案评估与后续流程](评估数据集质检方案.md)
- [数据集采集指南](数据集文档.md)
- [模型训练与导出](大模型文档.md)
- [`collector.py`](../src/feed_card_dataset/collector.py)
- [`matrix_collector.py`](../src/feed_card_dataset/matrix_collector.py)
- [`dataset_auditor.py`](../src/feed_card_dataset/dataset_auditor.py)
- [`semantic_qc.py`](../src/feed_card_dataset/semantic_qc.py)
- [`prepare_dataset.py`](../src/feed_card_dataset/prepare_dataset.py)
