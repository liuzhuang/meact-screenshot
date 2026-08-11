# Label Studio 任务导入

本文说明如何使用 `feed-card-label-studio` 生成预标注任务，并通过 API 创建或选择 Label Studio 项目。内容覆盖项目创建、Personal Access Token、DOM 预标注、QC 清单、本地图片访问和导入排查。人工标注完成后的处理步骤见[《Label Studio 标注回流》](label-studio-回流.md)。

截至 2026 年 8 月 1 日，当前受管数据集包含 800 个有效样本，人工确认问题清单包含 234 个 `suspect` 样本。旧的 `suspect.json` 包含 232 个 Luna 原始候选，不再作为正式修标清单。

## 一、导入结果

`feed-card-label-studio` 组合三类数据：

```text
feed_dataset_v2/raw/shots/*.png   -> Label Studio 原图
feed_dataset_v2/raw/labels/*.txt  -> predictions 中的 content_block 预标注框
QC manifest（可选）            -> data.qc_* 任务字段
```

脚本可以只生成任务 JSON，也可以通过 API 创建或选择 Label Studio 项目、配置本地文件存储并导入任务。

需要特别区分以下两类状态：

- `predictions` 是 DOM 标签转换后的预标注，尚未经过人工确认。
- `annotations` 是在 Label Studio 中检查、修正并提交后的正式标注。

全量导入完成后，预期显示 800 个任务、800 条预测和 0 条已提交标注。仅导入当前问题集时，预期显示 234 个任务、234 条预测和 0 条已提交标注。

## 二、准备环境

### 2.1 安装命令行入口

在项目根目录执行：

```bash
cd <repo-root>/model-training/feed-card
python3 -m venv .venv
source .venv/bin/activate
python -m pip install -e .
feed-card-label-studio --help
```

已有 `.venv` 时，只需激活环境。修改 `pyproject.toml` 中的命令行入口后，需要重新执行 `python -m pip install -e .`。

### 2.2 启动 Label Studio

Label Studio 统一使用仓库根目录，不随 `feed_dataset`、`feed_dataset_v2` 或后续数据集切换。修改旧进程的启动参数时，先停止旧进程，再使用以下方式启动：

```bash
cd /path/to/label-studio

LABEL_STUDIO_LOCAL_FILES_SERVING_ENABLED=true \
LABEL_STUDIO_LOCAL_FILES_DOCUMENT_ROOT=<repo-root>/model-training/feed-card \
poetry run label-studio --port 8081
```

路径约定如下：

- 服务级文档根目录固定为 `<repo-root>/model-training/feed-card`。
- 每个项目的 Local Files Storage 仍指向该项目对应的数据集图片目录，例如 `feed_dataset_v2/raw/shots`。
- v1 任务图片地址是 `/data/local-files/?d=feed_dataset/raw/shots/<文件名>.png`。
- v2 任务图片地址是 `/data/local-files/?d=feed_dataset_v2/raw/shots/<文件名>.png`。

`?d=` 后的路径始终相对于固定文档根目录。服务启动参数不再随数据集变化，但每个项目的 Local Files Storage 必须继续指向实际的 `<数据集>/raw/shots`，不能填写仓库根目录，也不要执行 Sync。

旧任务若仍使用 `/data/local-files/?d=shots/<文件名>.png`，说明它是在旧的分数据集文档根目录下生成的。切换固定根目录后，这类任务会指向不存在的仓库级 `shots/`。不要把新任务追加到旧项目；应先备份原始 JSON，再选择迁移旧任务的 `data.image`，或使用当前代码重新生成任务并创建空项目。迁移或重建后必须随机打开原图核验，不能只依据 API 导入计数判断成功。

2026 年 8 月 1 日已通过 Label Studio Task API 完成项目 7、8、10、11 的旧任务迁移，共更新 1271 个 `data.image`。项目 7、8 使用 `feed_dataset/raw/shots/`，项目 10、11 使用 `feed_dataset_v2/raw/shots/`。迁移报告和独立对账结果分别位于 `collection_logs/label-studio/path-root-migration-20260801T162955/apply-report.json`、`verification-report.json`；旧地址数量为 0，四个项目的抽样图片均返回 HTTP 200 和有效 PNG 文件头。迁移没有执行 Storage Sync。

修改启动环境变量后，需要重启 Label Studio。服务地址默认为 `http://localhost:8081`。

### 2.3 获取 Personal Access Token

Label Studio 界面中的 Personal Access Token 就是脚本需要的 API 凭据。入口通常位于右上角用户菜单的 Account & Settings 页面。

当前脚本默认使用 `--token-type personal`：先将 Personal Access Token 发送到 `/api/token/refresh`，换取短期 Bearer Token，再调用项目和任务 API。

在 `zsh` 中安全读取令牌：

```bash
read -rs "LS_PAT?粘贴 Label Studio Personal Access Token: "
echo
```

后续命令使用临时环境变量前缀：

```bash
LABEL_STUDIO_API_KEY="$LS_PAT" feed-card-label-studio ...
```

执行结束后清理变量：

```bash
unset LS_PAT
```

不要把令牌直接写入命令参数、JSON、Markdown 或 Git。令牌一旦出现在文档、聊天记录、截图或终端录屏中，应立即在 Label Studio 中撤销并重新生成。

## 三、常用导入命令

以下命令均在 `<repo-root>/model-training/feed-card` 下执行，并假定 `.venv` 已激活。

### 3.1 只生成全量任务 JSON

不指定 `--project-id` 或 `--create-project` 时，脚本只生成 JSON，不访问 Label Studio API，也不需要 Token：

```bash
feed-card-label-studio \
  --source feed_dataset_v2 \
  --out label-studio-tasks-all-800.json \
  --force \
  --expected-count 800
```

此模式适合审查生成结果或在 Label Studio 界面中手工 Import。由于脚本没有项目上下文，本地文件存储也不会自动配置，需要在目标项目中手工添加 `feed_dataset_v2/raw/shots`。

### 3.2 创建项目并导入全部 800 张

这是不附带 QC 字段的纯全量导入：

```bash
read -rs "LS_PAT?粘贴 Label Studio Personal Access Token: "
echo

LABEL_STUDIO_API_KEY="$LS_PAT" feed-card-label-studio \
  --source feed_dataset_v2 \
  --out label-studio-tasks-all-800.json \
  --force \
  --expected-count 800 \
  --api-url http://localhost:8081 \
  --token-type personal \
  --create-project "Feed Card 全量 800 标注"

unset LS_PAT
```

该命令会自动完成以下操作：

1. 校验数据集的 800 个样本及 YOLO 标签。
2. 生成包含 DOM 预标注的任务 JSON。
3. 创建带有 `content_block` 矩形标签配置的项目。
4. 创建或复用项目的本地文件存储 `feed_dataset_v2/raw/shots`。
5. 导入 800 个任务和 800 条预测。

### 3.3 创建项目并导入全部 800 张，同时附带 QC 字段

`--qc-manifest` 对全量导入不是必填项。只有需要在 Data Manager 中筛选 234 个问题样本时，才增加该参数：

```bash
read -rs "LS_PAT?粘贴 Label Studio Personal Access Token: "
echo

LABEL_STUDIO_API_KEY="$LS_PAT" feed-card-label-studio \
  --source feed_dataset_v2 \
  --out label-studio-tasks-all-800-with-qc.json \
  --force \
  --expected-count 800 \
  --qc-manifest collection_logs/feed-card-qc-luna/确认问题清单.json \
  --api-url http://localhost:8081 \
  --token-type personal \
  --create-project "Feed Card 全量 800 标注含 QC"

unset LS_PAT
```

没有 `--only-suspect` 时，任务数仍是 800：

- 234 个任务的 `qc_verdict` 为 `suspect`。
- 其余 566 个任务的 `qc_verdict` 为 `not_listed`。
- `not_listed` 只表示未出现在该清单中，不代表人工确认的 `ok`。

### 3.4 Pilot 通过后创建 234 张问题修标项目

本节只在[《Label Studio 标注回流》](label-studio-回流.md)中的三张样本 Pilot 通过后执行。正式任务必须从 `feed_dataset_v2` 生成：

```bash
read -rs "LS_PAT?粘贴 Label Studio Personal Access Token: "
echo

LABEL_STUDIO_API_KEY="$LS_PAT" feed-card-label-studio \
  --source feed_dataset_v2 \
  --out label-studio-tasks-234.json \
  --force \
  --expected-count 800 \
  --qc-manifest collection_logs/feed-card-qc-luna/确认问题清单.json \
  --only-suspect \
  --api-url http://localhost:8081 \
  --token-type personal \
  --create-project "Feed Card 234 问题修标"

unset LS_PAT
```

这里的 `--expected-count 800` 校验源数据集总数，不是过滤后的任务数。通过 `--only-suspect` 过滤后，实际导入 234 个任务。

### 3.5 导入已有空项目

已有项目必须使用与脚本一致的 `image`、`label`、`content_block` 和必填 `review_status` 配置，且默认必须没有任务：

```xml
<View>
  <Image name="image" value="$image" zoom="true" zoomControl="true"/>
  <RectangleLabels name="label" toName="image">
    <Label value="content_block" background="#FF6B6B"/>
  </RectangleLabels>
  <Choices name="review_status" toName="image" choice="single-radio" required="true">
    <Choice value="corrected"/>
    <Choice value="exclude"/>
  </Choices>
</View>
```

```bash
read -rs "LS_PAT?粘贴 Label Studio Personal Access Token: "
echo

LABEL_STUDIO_PROJECT_ID=8

LABEL_STUDIO_API_KEY="$LS_PAT" feed-card-label-studio \
  --source feed_dataset_v2 \
  --out label-studio-tasks-all-800.json \
  --force \
  --expected-count 800 \
  --api-url http://localhost:8081 \
  --project-id "$LABEL_STUDIO_PROJECT_ID"

unset LS_PAT LABEL_STUDIO_PROJECT_ID
```

`--project-id` 与 `--create-project` 必须二选一。已有项目存在任务时，脚本默认拒绝追加，防止重复导入。只有确认需要追加新任务时，才使用 `--allow-nonempty-project`。

## 四、DOM 标签如何进入 Label Studio

DOM 识别结果已经在采集阶段写入 `feed_dataset_v2/raw/labels/*.txt`，格式为归一化 YOLO 矩形：

```text
class_id x_center y_center width height
```

转换脚本会执行以下处理：

1. 读取 `raw/shots/*.png` 的原始宽高。
2. 校验对应的 `raw/labels/*.txt`。
3. 将 YOLO 坐标转换为 Label Studio 使用的 0–100 百分比坐标。
4. 把每个框写入 `predictions[0].result`，标签值为 `content_block`。
5. 保留 `original_width` 和 `original_height`，供 Label Studio 正确显示矩形。

任务结构示意：

```json
{
  "data": {
    "image": "/data/local-files/?d=feed_dataset_v2/raw/shots/example.png",
    "filename": "example.png",
    "source_shot_sha256": "<任务生成时的截图 SHA-256>",
    "source_label_sha256": "<任务生成时的标签 SHA-256>"
  },
  "predictions": [
    {
      "model_version": "dom-v1",
      "result": [
        {
          "from_name": "label",
          "to_name": "image",
          "type": "rectanglelabels",
          "value": {
            "x": 25.0,
            "y": 10.0,
            "width": 50.0,
            "height": 30.0,
            "rectanglelabels": ["content_block"]
          }
        }
      ]
    }
  ]
}
```

因此，DOM 框会随任务一起导入，但它们显示为预标注，不会自动变成已提交标注。人工检查后需要执行 Submit，Label Studio 才会生成 `annotations`。

## 五、`--qc-manifest` 会增加什么

`--qc-manifest` 不会增加截图、DOM 框或新的数据来源，只会在每个任务的 `data` 中增加以下字段：

| 字段 | 含义 |
|---|---|
| `qc_verdict` | `suspect`、`ok` 或 `not_listed` |
| `qc_missing` | 预计漏掉的卡片框数量 |
| `qc_extra` | 预计多出的 DOM 预标注框编号，编号从 1 开始 |
| `qc_bad_edges` | 预计边界错误的 DOM 预标注框编号，编号从 1 开始 |
| `qc_note` | 质检问题说明 |
| `qc_source` | 质检记录来源 |

当前正式清单 `collection_logs/feed-card-qc-luna/确认问题清单.json` 包含 234 个经过人工确认的 `suspect` 样本。原始 `suspect.json` 的 232 个结果只是 Luna 初筛候选；人工复核会排除误报，也可能补充漏报，因此最终数量不要求与原始候选一致。

参数组合的行为如下：

| 参数组合 | 输出任务数 | QC 字段 |
|---|---:|---|
| 不指定 `--qc-manifest` | 800 | 不写入 |
| 指定 `--qc-manifest` | 800 | 234 个 `suspect`，566 个 `not_listed` |
| 同时指定 `--qc-manifest` 和 `--only-suspect` | 234 | 全部为 `suspect` |

在全量含 QC 的项目中，可以在 Data Manager 中增加过滤条件 `qc_verdict = suspect`，直接定位 234 个问题任务。仅问题集项目已经完成过滤，不需要再次设置筛选条件。

## 六、本地图片配置自动化

通过 API 导入时，脚本会在任务导入前自动处理 Local Files Storage：

1. 查询目标项目已有的本地文件存储。
2. 如果已有存储路径等于 `<source>/raw/shots`，直接复用。
3. 否则创建标题为 `Feed Card Images` 的本地文件存储。
4. 完成存储配置后，再导入任务和预测。

脚本不会调用存储的 Sync。任务已经由 API 导入，额外执行 Sync 可能生成不带预标注的重复图片任务。

命令报告中的 `localFilesDocumentRoot` 是数据集目录的父目录；当前 v1、v2 都位于仓库根目录，因此两者输出相同的固定值。`localFilesStoragePath` 则是当前项目对应的 `<source>/raw/shots`，用于创建或复用该项目的 Local Files Storage。

自动配置成立的前提是 Label Studio 使用以下固定文档根目录启动：

```text
<repo-root>/model-training/feed-card
```

如果只生成 JSON 而不使用 API，脚本没有目标项目 ID，无法自动配置存储。此时需要在 Label Studio 的 Settings → Cloud Storage → Source Storage 中添加 Local Files，路径填写：

```text
<repo-root>/model-training/feed-card/feed_dataset_v2/raw/shots
```

保存即可，不要执行 Sync。

## 七、导入后的处理步骤

### 7.1 检查导入结果

全量项目应核对：

- Tasks 为 800。
- Predictions 为 800。
- Submitted annotations 初始为 0。
- 随机打开多张图片，原图和红色 `content_block` 矩形均能显示。
- 附带 QC 字段时，`qc_verdict = suspect` 能筛出 234 个任务。

问题集项目应核对：

- Tasks 为 234。
- Predictions 为 234。
- 每个任务的 `qc_verdict` 都是 `suspect`。

### 7.2 修正并提交标注

根据 QC 字段处理预标注：

- `qc_missing > 0`：补充漏掉的卡片框。
- `qc_extra` 非空：检查并删除对应编号的多余框。
- `qc_bad_edges` 非空：调整对应编号的边界。
- `qc_note`：作为问题定位提示，最终以图片内容和统一标注规范为准。
- 标签已经确认或修正完成：选择 `corrected`，并保留至少一个 `content_block` 框。
- 图片无法可靠判断且整张不进入训练：选择 `exclude`。

每张图片修正完成后执行 Submit。只修改矩形但未提交，不会形成正式 `annotations`。

### 7.3 进入标注回流

234 个 `suspect` 样本包含已经确认存在问题的 DOM 标签，不应原样用于训练。先在 Label Studio 中完成修标并 Submit，再导出原始 JSON。

后续预览校验、正式应用、审核图重建、排除清单发布和重新质检见[《Label Studio 标注回流》](label-studio-回流.md)。Label Studio 导出的 YOLO 目录不能直接作为 `feed-card-prepare` 的输入，因为它缺少原始采集 JSON、来源 URL、截图哈希和环境信息。

完整数据质量要求见[《评估数据集质检方案》](评估数据集质检方案.md)。

## 八、参数说明

| 参数 | 说明 |
|---|---|
| `--source` | 受管数据集目录，默认 `feed_dataset` |
| `--out` | 生成的任务 JSON，默认 `label-studio-tasks.json` |
| `--force` | 原子覆盖已经存在的 `--out` 文件 |
| `--expected-count` | 校验源数据集的有效样本总数 |
| `--model-version` | 写入预测的模型版本，默认 `dom-v1` |
| `--qc-manifest` | 可选的语义质检清单 |
| `--only-suspect` | 只输出清单中 `qc_verdict = suspect` 的任务，必须同时指定 `--qc-manifest` |
| `--create-project` | 创建项目并通过 API 导入，标题长度为 3–50 个字符 |
| `--project-id` | 导入已有项目，与 `--create-project` 互斥 |
| `--api-url` | Label Studio 地址，默认 `http://localhost:8081` |
| `--api-key-env` | Token 环境变量名，默认 `LABEL_STUDIO_API_KEY` |
| `--token-type` | `personal` 或 `legacy`，默认 `personal` |
| `--api-timeout` | 单次 API 请求超时秒数，默认 30 |
| `--allow-nonempty-project` | 允许向非空项目追加任务，可能造成重复导入 |

输出 JSON 必须位于受管数据集目录之外。`--force` 只覆盖 `--out` 指定的任务 JSON，不会修改源数据集中的截图、标签或采集元数据。

## 九、常见疑问

### 9.1 不指定项目也能执行吗

可以。不指定 `--project-id` 和 `--create-project` 时，命令只生成任务 JSON。

通过 API 导入时必须指定项目，并且只能选择一种方式：

- 新建项目：`--create-project "项目标题"`
- 已有项目：`--project-id <项目 ID>`

### 9.2 Personal Access Token 是 API Key 吗

对于当前脚本，是。把 Personal Access Token 放入默认环境变量 `LABEL_STUDIO_API_KEY`，并保持默认的 `--token-type personal`。

只有使用 Label Studio 旧版 Legacy Token 时，才指定 `--token-type legacy`。

### 9.3 全量导入为什么还要指定 `--qc-manifest`

不需要。纯全量导入可以完全省略 `--qc-manifest`。

全量导入附带该参数的唯一目的，是把问题类型和说明写入 800 个任务，便于在 Data Manager 中筛选 234 个 `suspect` 样本。只要没有 `--only-suspect`，它就不会减少全量任务数。

### 9.4 DOM 标注数据会导入吗

会。`raw/labels/*.txt` 中的 DOM 标签会转换为 Label Studio `predictions`，并以 `content_block` 矩形显示。

它们不是已提交的 `annotations`，仍需人工检查、修正并 Submit。

### 9.5 `--qc-manifest` 会额外导入哪些数据

只增加 `qc_verdict`、`qc_missing`、`qc_extra`、`qc_bad_edges`、`qc_note` 和 `qc_source` 六个任务字段。它不会增加图片、框或任务来源。

只有同时使用 `--only-suspect` 时，任务集合才会被过滤为清单中的 `suspect` 样本。

### 9.6 232 张和 234 张是什么关系

- `suspect.json`：232 个 Luna 原始候选。
- `确认问题清单.json`：234 个经过人工确认的问题样本，`reviewStatus` 为 `human_confirmed`。

正式修标使用 234 张确认清单。原始候选只保留为质检过程记录。

### 9.7 Codex CLI 收到的图片路径是什么

当前 v2 流程让 `feed-card-qc` 读取每轮新建的非排除审核图目录，将目录解析为绝对路径，再逐张传给 Codex CLI：

```text
codex ... --image <repo-root>/model-training/feed-card/collection_logs/feed-card-qc-luna-v2-20260801T120000-input/review/<文件名>.png
```

这些是带红框和框编号的审核图。`feed-card-label-studio` 使用的则是 `feed_dataset_v2/raw/shots/*.png` 原图，并从 `raw/labels/*.txt` 重建可编辑矩形。两条流程不会把带红框的审核图当作 Label Studio 原图。

## 十、常见错误与处理

### 10.1 `环境变量 LABEL_STUDIO_API_KEY 未设置`

先读取 Personal Access Token，再把变量作为单条命令的环境前缀传入：

```bash
read -rs "LS_PAT?粘贴 Label Studio Personal Access Token: "
echo

LABEL_STUDIO_API_KEY="$LS_PAT" feed-card-label-studio ...

unset LS_PAT
```

脚本会在生成输出文件和获取数据集锁之前检查该变量，因此凭据缺失不会留下新的任务 JSON。

### 10.2 `输出文件已存在`

明确允许覆盖时增加：

```bash
--force
```

脚本先写临时文件，再原子替换 `--out`，不会修改源数据集。

### 10.3 `已有任务占用锁`

该错误表示另一个采集、准备或数据集操作进程正在使用同一个数据集。新版错误信息会包含占锁进程的 PID 和命令，例如：

```text
已有任务占用锁: ... (pid=25088 command=feed-card-prepare)
```

可以检查进程状态：

```bash
ps -p 25088 -o pid=,etime=,command=
```

等待对应任务结束后重试。不要通过删除锁文件绕过仍在运行的进程，否则可能在读取标签时遇到并发修改。

### 10.4 `项目 <ID> 缺少有效任务数`

当前脚本在创建项目后会重新读取项目详情，避免直接使用字段不完整的创建响应。仍出现该错误时，先确认当前虚拟环境使用的是仓库最新代码：

```bash
source .venv/bin/activate
python -m pip install -e .
feed-card-label-studio --help
```

随后检查 Label Studio 的 `/api/projects/<ID>` 是否返回整数类型的 `task_number`。

### 10.5 项目已有任务，脚本拒绝导入

这是防重复保护。优先创建新项目或改用空项目。

`--allow-nonempty-project` 会向现有项目追加任务，只有已经确认任务集合不重复时才使用。

### 10.6 导入成功但图片打不开

按以下顺序检查：

1. Label Studio 是否以 `LABEL_STUDIO_LOCAL_FILES_SERVING_ENABLED=true` 启动。
2. `LABEL_STUDIO_LOCAL_FILES_DOCUMENT_ROOT` 是否为仓库根目录 `<repo-root>/model-training/feed-card`。
3. 项目的 Local Files Storage 是否为 `feed_dataset_v2/raw/shots`。
4. v2 任务地址是否为 `/data/local-files/?d=feed_dataset_v2/raw/shots/<文件名>.png`。
5. 对应图片是否真实存在于 `feed_dataset_v2/raw/shots`。

通过 API 执行当前脚本时，第 3 项会自动创建或复用。旧项目缺少存储记录时，可以手工添加 Local Files Storage，或者重新创建空项目并再次导入。不要在已导入任务的项目中执行存储 Sync。

匿名 `curl` 请求本地图片返回 401 可能只是缺少登录会话；已登录浏览器仍返回 404 时，优先检查项目存储记录和路径是否一致。

### 10.7 Personal Access Token 认证失败

确认使用默认的 `--token-type personal`。把 Personal Access Token 当作 Legacy Token 使用，会得到错误的认证头。

如果凭据曾经暴露，应先撤销旧 Token，再生成新 Token，不要继续排查旧凭据。

### 10.8 项目已创建，但存储配置或任务导入失败

项目创建属于独立的 API 操作，后续失败不会自动删除项目。错误信息会保留已经创建的项目 ID。

先在 Label Studio 中检查该项目的任务数。项目仍为空时，修复本地存储或连接问题后，使用 `--project-id <项目 ID>` 重试；项目已有任务时，先核对是否发生部分导入，不要直接增加 `--allow-nonempty-project`。

## 十一、推荐执行顺序

1. 使用第 2.2 节命令，以仓库根目录为固定文档根目录启动 Label Studio。
2. 按第 3 节选择全量项目、问题集项目或已有空项目，并执行导入。
3. 核对原图、预标注框、QC 字段、任务数和预测数。
4. 按 `qc_missing`、`qc_extra`、`qc_bad_edges` 和 `qc_note` 修标，选择处理状态并 Submit。
5. 全部目标任务提交后，按[《Label Studio 标注回流》](label-studio-回流.md)导出原始 JSON、预览校验并显式应用。

采集目录、标签格式和训练快照要求见[《数据集采集指南》](数据集文档.md)与[《模型文档》](大模型文档.md)。
