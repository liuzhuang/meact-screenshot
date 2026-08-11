# 常见问题

## DOM 坐标是否包含浏览器顶部区域？与窗口截图的差值如何处理？

不包含。`getBoundingClientRect()` 返回相对于页面 viewport 左上角的 CSS 坐标，不包含 Chrome 标签栏、地址栏等浏览器顶部区域。当前采集使用窗口截图，截图中包含这部分区域，因此纵坐标需要增加浏览器顶部区域的像素高度。

换算关系如下：

```text
截图 x = DOM x × devicePixelRatio
截图 y = DOM y × devicePixelRatio + chrome_h_px
```

其中：

```text
chrome_h_px = browserUiHeight × screenScale
```

实现位于 [`src/feed_card_dataset/yolo_labels.py`](src/feed_card_dataset/yolo_labels.py)。横坐标不增加固定偏移；[`src/feed_card_dataset/geometry.py`](src/feed_card_dataset/geometry.py) 会校验窗口截图宽度与 viewport 宽度是否一致。

`browserUiHeight` 默认是 `87 pt`。坐标转换前，程序还会通过以下关系校验顶部区域：

```text
实际非页面高度 = 截图高度 - viewport 高度 × devicePixelRatio
```

如果实际值与配置值换算出的 `chrome_h_px` 相差超过 `4 px`，程序会拒绝该样本，并提示通过 `--browser-ui-height` 校准。不要在其他处理阶段再次增加顶部偏移，否则会造成重复偏移。

如果后续改为只截取页面 viewport，则截图原点与 DOM 原点一致，不应再增加 `chrome_h_px`。

## `--min-cards` 和 `--max-cards` 还生效吗？

仍然生效。这两个参数是样本质量校验阈值，不控制截图范围，也不会把卡片列表截断到指定数量。DOM 卡片完成几何裁剪和无效框过滤后，如果有效卡片数不在允许范围内，程序会拒绝整条样本。

`feed-card-collect` 和 `feed-card-label` 默认使用 `--min-cards 1` 和 `--max-cards 15`。默认配置下，列表页与详情页都允许一张有效卡片；显式提高 `--min-cards` 后，采集器仍会对详情页保留单卡支持：

- 列表页使用命令行传入的 `--min-cards`。
- X、微博、知乎和 Reddit 的已识别详情页自动使用最小值 `1`。
- 有效卡片数为 `0` 时始终拒绝，不会生成空标签。
- 所有页面都使用命令行传入的 `--max-cards`。

例如，传入 `--min-cards 5 --max-cards 12` 时，列表页接受 `5–12` 张有效卡片，四站已识别的详情页接受 `1–12` 张有效卡片。Product Hunt 首版只支持 topic 列表页。

单卡页面是已支持站点的有效页面形态，因此默认下限设为 `1`。零卡、跳转到登录或风控页面、选择器完全失效等问题，继续由结构化页面提取错误、DOM 双读和几何检查发现；但一个稳定加载且语义正确的单卡列表会被接受，这是支持长图文卡片的明确取舍。如果某个专项列表必须同屏出现多张卡片，应显式提高 `--min-cards`。最大卡片数仍用于发现选择器范围过大、重复命中或页面结构异常。

列表页和详情页可以同时写入 URL 文件，由一次 `feed-card-collect` 或 `feed-card-collect-matrix` 运行完成采集，不再需要按页面类型拆分命令。详情页类型根据截图元数据中的最终 URL 判断；如果详情页请求被重定向到列表页，不会错误地按详情页规则放宽。DOM 稳定性、截图哈希、坐标、卡片宽度一致性、最小框尺寸和最大卡片数等检查保持不变。

详情页识别位于 [`src/feed_card_dataset/collector.py`](src/feed_card_dataset/collector.py)，卡片数校验位于 [`src/feed_card_dataset/yolo_labels.py`](src/feed_card_dataset/yolo_labels.py)。

## 页面提取错误和主题不匹配如何处理？

页面 JavaScript 提取失败时，采集器输出结构化错误，并保留错误类型、原始消息、最终 URL、页面 `readyState` 和当前选择器。这样可以区分选择器未匹配、页面尚未加载完成和其他脚本错误，不再只显示缺少 JSON 的通用提示。单个 URL 在完成 `--retries` 次重试后仍没有可见卡片或主题背景时，程序跳过该 URL 的剩余截图次数并继续后续 URL，最终以非零状态报告本批次存在拒收；未知错误码或 `JAVASCRIPT_ERROR` 会终止批次，避免把提取器代码回归当成页面局部问题。AppleScript、窗口或 JSON 损坏等基础设施错误也不会被伪装成页面提取错误。

主题检查采用连续确认策略。单次主题不匹配时，程序先拒收当前样本并再次检查；连续两次主题不匹配才终止当前批次。窗口尺寸或浏览器缩放不匹配仍会立即终止，因为这两类错误会影响后续全部截图，继续采集没有有效结果。

## 重复执行采集脚本，是否会重复截图？

取决于执行入口：

- 重复执行 `feed-card-collect-matrix` 时，程序会重新校验现有截图、元数据、标签、审核图、采集环境和站点配额。已经完成的组合会直接跳过，不再截图；未达到配额的组合只继续补采缺少的样本。
- 重复执行 `feed-card-collect` 时，默认会重新导航并截图。使用相同 `--batch` 和 `--target-per-site` 时，已经达到配额的站点会跳过；未启用站点配额时，每次执行都会发起新一轮采集。

重新截图不会覆盖已有文件。程序会从数据集中的最大编号继续命名；如果新截图的 SHA-256 与已有有效截图完全相同，该样本会被拒收并移入 `rejected/`，不会重复进入有效数据集。

当前去重只能识别像素完全相同的截图。同一 URL 和滚动位置在不同进程之间不会提前去重；页面中的时间、动画或内容稍有变化，就会产生不同哈希，并可能作为新样本保存。因此，重复执行 `feed-card-collect-matrix` 适合断点续采，但不能把截图哈希理解为语义近似去重。

## 训练后项目根目录中的 `yolov8n.pt` 是什么？

`yolov8n.pt` 是 Ultralytics 官方提供的 YOLOv8 Nano 预训练权重，用于初始化训练，不是当前数据集训练出的最终模型。`feed-card-train` 默认把 `--model` 设置为 `yolov8n.pt`；文件不存在时，Ultralytics 会自动下载。因为该参数是相对路径，下载文件会保存到执行命令时的当前工作目录，所以从项目根目录运行训练后会在根目录看到它。

训练过程中的文件关系如下：

```text
yolov8n.pt
  ↓ 使用当前数据集微调
runs/feed_detect/<训练名称>/weights/
├── best.pt   # 验证指标最好的模型
└── last.pt   # 最后一个 epoch 保存的模型
```

例如，使用 `--name smoke` 运行一次冒烟训练后，实际训练产物位于：

```text
runs/feed_detect/smoke/weights/best.pt
runs/feed_detect/smoke/weights/last.pt
```

默认模型参数和训练输出目录分别定义在 [`src/feed_card_dataset/model_pipeline.py`](src/feed_card_dataset/model_pipeline.py) 的 `model` 与 `project` 参数中。

`yolov8n.pt` 可以保留，后续训练会直接复用，避免再次下载；也可以删除，下次使用默认模型训练时会重新下载。该文件不应提交到 Git。当前 `.gitignore` 未忽略它，提交前需要检查 `git status`，避免误加入版本库。
