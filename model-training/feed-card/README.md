# Feed Card Dataset Builder

Feed Card Dataset Builder 在 macOS 上控制 Chrome，按 URL 清单采集 X、微博、知乎、Reddit 和 Product Hunt 信息流截图，并使用同一时刻的 DOM 卡片坐标生成 YOLO 标签与审核图。项目同时提供数据预处理、YOLOv8n 训练、评估及 ONNX、CoreML 导出入口。

采集命令只依赖 Pillow。训练与导出依赖通过可选的 `train` 依赖组安装，不影响基础采集环境。

## 功能范围

- 绑定指定 Chrome 窗口，避免截取错误窗口。
- 控制主屏、副屏及窗口外框宽高。
- 截图前后读取 DOM，拒绝布局发生变化的样本。
- 生成原图坐标系的 YOLO 标签和带框审核图。
- 按站点累计批次目标，中断后可以原样重跑并只补缺口。
- 使用一个命令顺序执行 24 组基础采集环境。
- 审计并隔离残缺、损坏或重复的数据集样本。
- 预览或永久删除整个数据集目录。
- 防止多个进程同时修改同一数据集或控制同一 Chrome 窗口。
- 校验窗口尺寸、浏览器缩放、页面主题、截图哈希和卡片数量。
- 校验有效样本并生成固定为 1344×800 的分层训练数据集。
- 使用文档规定的矩形输入和增强参数训练、评估 YOLOv8n。
- 导出 ONNX 或 CoreML，并校验输入形状为 `[1, 3, 800, 1344]`。
- 使用 ONNX 或 CoreML 对真实截图执行置信度过滤、NMS、坐标还原和完整性过滤。

## 环境要求

- macOS
- Google Chrome
- Python 3.10 或更高版本
- CoreML 导出要求 Python 3.10–3.13
- Chrome 已启用「视图 → 开发者 → 允许来自 Apple 事件的 JavaScript」

## 安装

```bash
cd model-training/feed-card
python3 -m venv .venv
source .venv/bin/activate
python -m pip install -e .
```

需要训练、评估或导出模型时，再安装可选依赖：

```bash
python -m pip install -e '.[train]'
```

仓库不包含历史 URL 清单、截图、标签、训练快照、日志或权重。先复制脱敏示例，再按自己的账号和采集目标编辑本地 `urls.txt`：

```bash
cp examples/social-feed-urls.example.txt urls.txt
```

## 开始采集

```bash
feed-card-collect \
  --urls urls.txt \
  --out feed_dataset \
  --batch chrome_w1728_zoom90_light \
  --display main \
  --window-width 1728 \
  --window-height 988 \
  --samples-per-url 1 \
  --target-per-site 8 \
  --expect-zoom 90 \
  --expect-theme light
```

完整的 24 个环境组合、参数说明和数据配额见[数据集采集指南](docs/数据集文档.md)。

### 新站点增量采集

知乎、Reddit 和 Product Hunt 已接入 `feed-card-collect` 与 `feed-card-collect-matrix`。为增量采集准备独立的本地 URL 文件和输出目录，先用 `--dry-run` 检查矩阵：

```bash
feed-card-collect-matrix \
  --urls urls-new-sites.local.txt \
  --out feed_dataset_new_sites \
  --dry-run
```

正式扩量前，先用独立目录对每个站点采一张并人工检查四件套：

```bash
feed-card-collect \
  --urls urls-new-sites.local.txt \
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

逐张检查 `review/`、`raw/shots/`、`raw/labels/` 与同名 JSON；通过后再执行完整矩阵。所有这些目录都已被 `.gitignore` 排除。

## 一次执行基础矩阵

```bash
feed-card-collect-matrix \
  --urls urls.txt \
  --out feed_dataset
```

该命令顺序执行「4 个窗口档位 × 3 个缩放档位 × 2 个主题」。窗口尺寸和主副屏由脚本自动切换；浏览器缩放和站点主题需要按提示分 6 组设置，采集器会在每张截图后校验实际环境。同一 Chrome 窗口不能并发执行多个组合。

脚本会跳过已经达到配额的组合，并继续补采未完成组合。只查看待执行命令时使用：

```bash
feed-card-collect-matrix --urls urls.txt --out feed_dataset --dry-run
```

每次正式执行都会把矩阵入口和采集子进程的标准输出、错误输出完整保存到 `collection_logs/feed-card-collect-matrix-<时间>-<进程号>.log`，同时继续实时显示在控制台。启动时打印的 `logging.path` 是本次日志的绝对路径；`--dry-run` 不创建日志。

## Label Studio 预标注

把原始截图和现有 YOLO 标签转换为可直接导入 Label Studio 的 `predictions` JSON：

```bash
feed-card-label-studio \
  --source feed_dataset \
  --out label-studio-tasks.json \
  --expected-count 800
```

Label Studio 需要允许读取本地图片。进入 `model-training/feed-card` 后，将当前目录的绝对路径设置为 `localFilesDocumentRoot`。任务图片路径包含数据集目录，例如 `feed_dataset/raw/shots/<文件名>.png`；引用的是原图，不是已经绘制红框的 `review/` 审核图。

需要在全部任务中筛选 Luna 标出的 232 张时，增加质检清单：

```bash
feed-card-label-studio \
  --source feed_dataset \
  --out label-studio-tasks.json \
  --expected-count 800 \
  --qc-manifest collection_logs/feed-card-qc-luna/suspect.json
```

任务会增加 `filename`、`qc_verdict`、`qc_missing`、`qc_extra`、`qc_bad_edges`、`qc_note` 和 `qc_source` 字段。在 Data Manager 中按 `qc_verdict = suspect` 过滤即可得到 232 张；未列入清单的任务标记为 `not_listed`，不冒充已人工确认的 `ok`。

如需创建项目并直接导入，先把 Account & Settings 中的个人令牌放入环境变量，再执行：

```bash
feed-card-label-studio \
  --source feed_dataset \
  --out label-studio-tasks.json \
  --expected-count 800 \
  --qc-manifest collection_logs/feed-card-qc-luna/确认问题清单.json \
  --only-suspect \
  --create-project "Feed Card 234 问题修标"
```

`--only-suspect` 只输出 manifest 中 verdict 为 `suspect` 的任务。修标优先使用人工确认后的 234 张清单；原始 Luna 232 张可改用 `suspect.json`。默认连接 `http://localhost:8081`，从 `LABEL_STUDIO_API_KEY` 读取个人令牌并换取短期访问令牌。导入已有空项目时改用 `--project-id ID`；旧版令牌需额外指定 `--token-type legacy`。脚本不把令牌写入参数、JSON 或运行报告，并默认拒绝向已有任务的项目重复导入。

## 模型流程

采集任务结束并释放数据集锁后，生成训练快照：

```bash
feed-card-prepare --source feed_dataset --out feed_train
```

生成临时训练快照时，可以排除人工确认的问题样本：

```bash
feed-card-prepare \
  --source feed_dataset \
  --out feed_train \
  --exclude-manifest collection_logs/feed-card-qc-luna/确认问题清单.json
```

`--exclude-manifest` 读取清单中的 `results[].filename`，仅从本次训练快照中跳过对应样本，不删除或修改 `feed_dataset/` 中的原始截图和标签。`prepare-report.json` 会记录原始样本数、排除数和清单路径。修正标签后，使用新的输出目录并去掉该参数，即可重新纳入这些样本。

命令会校验四件套和采集环境元数据，以来源 URL 为不可拆分组、按「站点 × 逻辑宽度」保持 train/val 覆盖，随后变换标签、生成 10 张抽检图，并输出卡片宽度的 p1、p50、p99 和建议的 `scale` 下限。这样同一页面在不同宽度下采到的截图不会同时进入训练集和验证集。输出目录已存在时会拒绝覆盖。

生成的 `data.yaml` 和分组清单使用绝对路径，避免受 Ultralytics 全局 `datasets_dir` 配置影响。移动 `feed_train/` 后需要重新运行预处理。

安装训练依赖后运行：

```bash
feed-card-train --data feed_train/data.yaml
feed-card-evaluate runs/feed_detect/v1/weights/best.pt --data feed_train/data.yaml
feed-card-export runs/feed_detect/v1/weights/best.pt --format onnx
feed-card-export runs/feed_detect/v1/weights/best.pt --format coreml
feed-card-predict runs/feed_detect/v1/weights/best.onnx screenshot.png --out prediction.png
feed-card-predict runs/feed_detect/v1/weights/best.mlpackage screenshot.png --out prediction-coreml.png
```

`feed-card-prepare` 会把验证来源写成 `dom_holdout`；这部分只用于流程验证，`feed-card-evaluate` 的 Ultralytics 内置验证只用于训练监控。正式精度验收仍需使用 150 张独立人工标注的验证集，将其 `validationProvenance` 声明为 `manual_independent`，并在导出的固定 1344×800 模型输入上完成。

## 命令

| 命令 | 用途 |
|---|---|
| `feed-card-collect` | 按 URL 清单完成导航、滚动、截图、标签转换和审核图生成 |
| `feed-card-collect-matrix` | 顺序执行 24 组基础环境组合，支持中断后继续补采 |
| `feed-card-capture` | 调试单个 Chrome 窗口的同步截图和 DOM 提取；写入标准数据集目录时自动加锁 |
| `feed-card-label` | 将已有截图和 DOM 元数据转换为 YOLO 标签；读写标准数据集目录时自动加锁 |
| `feed-card-audit` | 检查并隔离残缺、损坏或重复的数据集样本 |
| `feed-card-delete` | 预览或永久删除整个数据集目录 |
| `feed-card-label-studio` | 将原图 YOLO 标签转换为 Label Studio 预标注任务 JSON |
| `feed-card-prepare` | 校验并生成分层、固定画布的训练数据集 |
| `feed-card-train` | 使用项目固定参数训练 YOLOv8n |
| `feed-card-evaluate` | 评估整体或分组验证集 |
| `feed-card-export` | 导出并校验 ONNX 或 CoreML 模型 |
| `feed-card-predict` | 使用 ONNX 或 CoreML 检测真实截图并输出原图坐标、JSON 和标框图 |

## 项目结构

```text
.
├── src/feed_card_dataset/
│   ├── collector.py       # 批次采集、配额、去重和汇总
│   ├── capture.py         # Chrome 窗口截图与 DOM 双读校验
│   ├── geometry.py        # 截图、窗口和 viewport 几何校验
│   ├── letterbox.py       # 固定画布尺寸与原图、画布坐标互换
│   ├── yolo_labels.py     # YOLO 标签转换和审核图生成
│   ├── matrix_collector.py # 24 组基础环境的顺序采集
│   ├── dataset_auditor.py  # 数据集检查与异常样本隔离
│   ├── dataset_deleter.py  # 数据集目录删除
│   ├── dataset_integrity.py # 有效样本与环境一致性校验
│   ├── dataset_lock.py     # 数据集和 Chrome 窗口进程锁
│   ├── label_studio_export.py # Label Studio 预标注任务转换
│   ├── prepare_dataset.py  # 固定画布、分层拆分、抽检与尺度统计
│   ├── model_pipeline.py   # 训练、评估及 ONNX、CoreML 导出
│   ├── onnx_inference.py   # ONNX/CoreML 推理、坐标还原和真实截图验证
│   └── dom_extractor.js   # 五站内容卡片 DOM 提取器
├── tests/                 # 数据采集流程测试
├── examples/              # 脱敏 URL 清单示例
└── docs/                  # 数据采集与模型设计文档
```

## 输出目录

`feed_dataset/` 是默认的数据集工作目录，由 `--out` 参数指定。采集器在这里保存通过校验的样本和被拒绝样本；默认目录已加入 `.gitignore`，不会提交到 Git。

```text
feed_dataset/
├── .feed-card-dataset.json
├── raw/
│   ├── shots/
│   │   ├── x_<batch>_00001.png
│   │   └── x_<batch>_00001.json
│   └── labels/
│       └── x_<batch>_00001.txt
├── review/
│   └── x_<batch>_00001.png
└── rejected/
    └── x_<batch>_00002/
        ├── raw/shots/
        ├── raw/labels/
        ├── review/
        └── cleanup.json
```

| 子目录 | 内容与用途 |
|---|---|
| `.feed-card-dataset.json` | 数据集格式与版本标识。采集器创建该文件，删除命令据此确认目标，防止误删普通目录。 |
| `raw/shots/` | 保存浏览器窗口原始 PNG 截图及同名 JSON 元数据。JSON 包含来源 URL、滚动位置、窗口与 viewport 几何信息、主题、截图哈希和 DOM 卡片坐标。 |
| `raw/labels/` | 保存从截图和 DOM 元数据转换得到的 YOLO 标签。每行表示一个内容卡片，文件名与截图一致。 |
| `review/` | 保存绘制了标签框的审核图，用于人工检查框的位置和完整性，不作为训练输入。 |
| `rejected/<样本名>/` | 保存采集或审计阶段拒绝的样本，并保留 `raw/shots`、`raw/labels`、`review` 相对结构，避免同名原图和审核图互相覆盖。审计脚本会额外写入 `cleanup.json` 说明隔离原因。失败发生得较早时，目录中可能只有部分文件。这里的样本不计入有效配额。 |

一个完整的有效样本由四个同名文件组成：截图 PNG、元数据 JSON、YOLO 标签 TXT 和审核图 PNG。重新运行同一批次时，只有四个文件通过格式、哈希、尺寸、标签和采集环境校验后才计入已完成数量。

## 审计与隔离异常数据

默认只检查并输出问题，不移动文件：

```bash
feed-card-audit --out feed_dataset
```

确认结果后，将可安全处理的残缺、损坏和完全重复样本移入 `rejected/`：

```bash
feed-card-audit --out feed_dataset --apply
```

相同截图对应不同标签、未知文件、符号链接和采集锁不会自动处理。采集和审计命令会互斥占用数据集；采集命令还会占用目标 Chrome 窗口。锁被占用时新任务直接退出，避免多个进程同时导航、写入或移动样本。隔离先写入临时目录，完成后再切换为最终目录；中断后重新运行审计命令即可续搬或完成切换。审计命令不永久删除文件。

返回码 `0` 表示有效区已经干净，`1` 表示仍有待处理问题，`2` 表示参数、目录或文件操作失败。

## 删除数据集

默认只显示将要删除的数据集目录：

```bash
feed-card-delete --out feed_dataset
```

确认路径后，增加 `--yes` 永久删除整个目录及其全部内容：

```bash
feed-card-delete --out feed_dataset --yes
```

删除操作不可恢复。命令只接受包含有效 `.feed-card-dataset.json` 标识且根目录中没有未受管内容的数据集；旧版本创建的数据集可以使用原有 `.feed-card-dataset.lock` 作为兼容标识。命令拒绝删除当前工作目录及其父目录、用户主目录及其父目录、文件系统根目录和符号链接。删除过程中会占用基于数据集绝对路径的外部锁，目录改名后锁仍然有效。删除中断时会报告剩余数据位置；已经删除的文件无法恢复。

## 测试

```bash
python -m unittest discover -s tests -v
```

## 文档

- [数据集采集指南](docs/数据集文档.md)
- [内容卡片检测设计](docs/技术方案.md)
- [模型训练与导出](docs/大模型文档.md)

## 数据与许可

真实截图、标签、URL、训练快照、日志和权重可能包含用户内容或第三方资产，均由 `.gitignore` 排除，不应随仓库公开。

训练流程依赖 Ultralytics；本仓库整体采用 `AGPL-3.0-only`，覆盖公开的训练代码与随应用分发的模型。若要在不遵循 AGPL 的条件下使用 Ultralytics 代码或模型，需要另行取得适用的商业许可。
