# meact-screenshot Core ML 多矩形集成

本文说明如何把 feed-card Core ML 模型集成到 `<repo-root>`，让自动拾取一次返回多个内容卡片矩形，并复用现有候选展示、鼠标选择、数字键选择和手动框选流程。

> 当前状态：`meact-screenshot` 已接入 `FeedCardDetector.mlpackage`。本文记录模型资源、解码契约、坐标转换、测试和验收方式。

## 一、目标与边界

集成后的模型分支需要满足以下合同：

- 使用 Core ML 原生 API，不通过 ONNX Runtime 执行 feed-card 模型。
- 输入 `CaptureWindowController` 已裁出的浏览器源窗口图片。
- 一次推理可以返回 0～4 个完整卡片矩形，不再限制为单个主贴。
- 返回类型保持 `[AutoRegionPickResult]`。
- 每个矩形使用分析窗口内、左下原点的逻辑点坐标。
- Core ML 模型已经执行 NMS，Swift 不再执行第二次 NMS。
- 无结果、模型加载失败或输出校验失败时，沿用当前手动框选处理。

本文不处理模型重新训练、Label Studio 修标或正式精度验收。模型质量要求仍以 [导出模型和验证](导出模型和验证.md) 为准。

## 二、当前代码接入点

`meact-screenshot` 当前使用 Core ML 多框模型，候选展示流程接收模型解码后的矩形数组。

| 文件 | 当前行为 | 集成后的处理 |
|---|---|---|
| `MainPostRegionPredictor.swift` | 运行 `main-post-416.onnx`，最终只返回 0 或 1 个结果 | 新增 `FeedCardRegionPredictor.swift`，运行 Core ML 并返回多个结果 |
| `MainPostModelContract.swift` | 416×416、单框 Top-1 解码 | 保留不动；新增 1344×800 的 `FeedCardModelContract.swift` |
| `CaptureWindowController.swift` | 模型分支调用 `MainPostRegionPredictor.predict` | 改为调用 `FeedCardRegionPredictor.predict` |
| `handleAutoRegionEngineSuccess` | 接收 `[AutoRegionPickResult]` 并展示全部结果 | 直接复用 |
| `SelectionOverlayView.swift` | 遍历 `candidateRects` 并绘制编号矩形 | 直接复用 |
| 数字键候选 | 支持 1～4 | 直接复用，因此模型分支最多展示 4 个候选 |

现有 `MainPostModelContract` 的输入尺寸、归一化和单框解码都与 feed-card 模型不同，不应在原合同中增加条件分支。两个模型合同分开可以避免坐标规则互相影响。

## 三、运行流程

```mermaid
flowchart TD
    A["浏览器源窗口 CGImage"] --> B["居中 Letterbox 到 1344×800"]
    B --> C["FeedCardDetector Core ML 推理"]
    C --> D["读取 coordinates[N,4] 与 confidence[N,80]"]
    D --> E["校验类别零填充并解码每一行"]
    E --> F["还原原图像素坐标并删除贴边框"]
    F --> G["按置信度排序，最多保留 4 个"]
    G --> H["转换为多个 AutoRegionPickResult"]
    H --> I["现有候选覆盖层展示与选择"]
```

`CaptureWindowController.startAutoRegionPick` 已完成以下工作：

1. 找到鼠标所在的受支持浏览器窗口。
2. 从完整屏幕截图裁出源窗口图片。
3. 记录源窗口逻辑尺寸 `analysisTargetSize`。
4. 记录源窗口在屏幕内的偏移 `analysisOffset`。
5. 在后台线程执行模型预测。

Core ML 预测器只返回分析窗口内的逻辑矩形。`handleAutoRegionEngineSuccess` 会统一加上 `analysisOffset`，因此预测器内不能再次添加窗口原点。

## 四、Core ML 模型合同

### 4.1 模型产物

源模型位于：

```text
<repo-root>/model-training/feed-card/runs/feed_detect/v1/weights/best.mlpackage
```

集成到 App 后使用固定资源名：

```text
macosApp/MeactShotNote/MeactShotNote/Resources/FeedCardDetector.mlpackage
```

Xcode 构建时会把 `.mlpackage` 编译为 App 内的 `FeedCardDetector.mlmodelc`。运行时应加载编译后的资源，不直接读取开发仓库中的模型路径。

### 4.2 输入

| 名称 | 类型 | 值 |
|---|---|---|
| `image` | RGB Image | 1344×800 的 Letterbox 图片 |
| `confidenceThreshold` | Double | `0.15` |
| `iouThreshold` | Double | `0.30` |

初次集成显式传入两个阈值，避免依赖可选输入的默认值。阈值调整需要先在 Python 中重新执行同图比较。

### 4.3 输出

| 名称 | 形状 | 含义 |
|---|---|---|
| `coordinates` | `[N, 4]` | NMS 后的相对坐标 `[centerX, centerY, width, height]` |
| `confidence` | `[N, 80]` | 第 0 列是 `content_block`，其余 79 列必须为零 |

`N` 是本次推理返回的矩形数量，可以为 0，也可以大于 1。实现必须遍历 `0..<N`，不能只读取第 0 行。

### 4.4 `[N,80]` 校验

当前模型只有一个训练类别。80 列是 Ultralytics 为 Core ML NMS 添加的兼容填充，不代表存在 80 个业务类别。

每次推理至少执行以下检查：

```text
coordinates.shape == [N, 4]
confidence.shape == [N, 80]
coordinates 和 confidence 不包含 NaN 或 Infinity
max(abs(confidence[:, 1...79])) <= 1e-6
score = confidence[row, 0]
```

任何附加类别列出现非零值时，本次推理按模型输出无效处理，不继续展示候选。

## 五、多矩形处理规则

Core ML 输出已经完成置信度过滤和 NMS。Swift 侧按以下顺序处理：

1. 校验两个输出数组的形状和数值。
2. 遍历全部 `N` 行，而不是读取 `results.first`。
3. 从 `confidence[row, 0]` 读取 `content_block` 分数。
4. 把每一行相对 `xywh` 坐标转换为 1344×800 画布上的 `xyxy`。
5. 还原到源窗口图片像素坐标。
6. 删除贴近源窗口四边 4 像素以内的截断卡片。
7. 按置信度从高到低排序。
8. 最多返回前 4 个 `AutoRegionPickResult`。

返回上限使用现有 `AutoRegionEngine.defaultLimit`。当前覆盖层和鼠标选择可以处理多个矩形，数字键只定义了 1～4，因此第一版不展示第 5 个及之后的候选。

以下写法会把模型重新限制为单矩形，集成时不得保留：

```swift
guard let result = results.first else { return [] }
return [result]
```

正确的返回语义是：

```swift
return decodedResults
    .sorted { $0.confidence > $1.confidence }
    .prefix(AutoRegionEngine.defaultLimit)
    .map { $0 }
```

Core ML 已按 `iouThreshold=0.30` 执行 NMS，不应再调用 `AutoRegionPicker` 或增加第二套 NMS。

## 六、Letterbox 与坐标还原

### 6.1 输入预处理

Swift 必须复现 Python 的固定预处理：

```text
canvasWidth  = 1344
canvasHeight = 800
paddingColor = RGB(114, 114, 114)

scale = min(1344 / sourceWidth, 800 / sourceHeight)
resizedWidth  = roundToNearestEven(sourceWidth  * scale)
resizedHeight = roundToNearestEven(sourceHeight * scale)
padX = (1344 - resizedWidth)  / 2
padY = (800  - resizedHeight) / 2
```

缩放使用双线性插值。传给 Core ML 的 `CVPixelBuffer` 必须已经是 1344×800，不能再让 Vision 执行 `.centerCrop`、`.scaleFill` 或其他隐式缩放。

本集成直接使用 `MLModel.prediction(from:)`，不使用 `VNCoreMLRequest`。这样可以避免 Vision 再次改变图片尺寸和坐标方向。

### 6.2 画布坐标

对 Core ML 返回的一行相对坐标：

```text
centerX = relativeCenterX * 1344
centerY = relativeCenterY * 800
width   = relativeWidth   * 1344
height  = relativeHeight  * 800

canvasX1 = centerX - width / 2
canvasY1 = centerY - height / 2
canvasX2 = centerX + width / 2
canvasY2 = centerY + height / 2
```

该阶段使用左上原点的画布像素坐标。

### 6.3 源窗口图片坐标

```text
sourceX1 = (canvasX1 - padX) / scale
sourceY1 = (canvasY1 - padY) / scale
sourceX2 = (canvasX2 - padX) / scale
sourceY2 = (canvasY2 - padY) / scale
```

先用未裁剪的坐标执行完整性判断：

```text
sourceX1 > 4
sourceY1 > 4
sourceX2 < sourcePixelWidth - 4
sourceY2 < sourcePixelHeight - 4
```

未通过的框不进入 App 候选列表。通过后再把坐标限制到源图片范围。

### 6.4 AppKit 逻辑坐标

`AutoRegionPickResult.rect` 使用左下原点的逻辑点坐标。转换公式与当前 `MainPostModelContract.decode` 保持一致：

```text
logicalScaleX = targetLogicalWidth  / sourcePixelWidth
logicalScaleY = targetLogicalHeight / sourcePixelHeight

logicalX = sourceX1 * logicalScaleX
logicalY = targetLogicalHeight - sourceY2 * logicalScaleY
logicalWidth  = (sourceX2 - sourceX1) * logicalScaleX
logicalHeight = (sourceY2 - sourceY1) * logicalScaleY
```

`backingScaleFactor` 已包含在图片像素尺寸与 `analysisTargetSize` 的比例中，不应再额外乘除一次。

## 七、实施步骤

### 7.1 添加模型资源

```bash
cd <repo-root>

cp -R \
  <repo-root>/model-training/feed-card/runs/feed_detect/v1/weights/best.mlpackage \
  macosApp/MeactShotNote/MeactShotNote/Resources/FeedCardDetector.mlpackage
```

当前 Xcode 工程使用文件系统同步分组。模型放进 `MeactShotNote/Resources` 后仍需通过构建结果确认它已经进入 App 资源目录。

### 7.2 新增可测试的模型合同

新增文件：

```text
StitcherKit/Sources/StitcherKit/FeedCardModelContract.swift
```

该文件只负责以下确定性逻辑：

- 1344×800 Letterbox 几何参数。
- `[N,4]` 和 `[N,80]` 形状、有限值及零填充校验。
- 全部 N 行坐标解码。
- 4 像素完整性过滤。
- 左上原点像素坐标到左下原点逻辑坐标的转换。
- 置信度排序和最多 4 个候选的限制。

建议公开一个不依赖 `MLMultiArray` 的测试入口：

```swift
public static func decode(
    coordinates: [[Double]],
    confidence: [[Double]],
    sourcePixelSize: CGSize,
    targetLogicalSize: CGSize,
    limit: Int = AutoRegionEngine.defaultLimit
) throws -> [AutoRegionPickResult]
```

Core ML 数组读取留在 App target，StitcherKit 测试只传普通数组。

### 7.3 新增 Core ML 预测器

新增文件：

```text
macosApp/MeactShotNote/MeactShotNote/FeedCardRegionPredictor.swift
```

预测器职责保持最小：

1. 从 Bundle 加载 `FeedCardDetector.mlmodelc`。
2. 使用静态共享实例复用 `MLModel`。
3. 按固定 Letterbox 参数创建 1344×800 `CVPixelBuffer`。
4. 显式传入图片、`0.15` 和 `0.30`。
5. 读取两个 `MLMultiArray`，转换为普通二维数组。
6. 调用 `FeedCardModelContract.decode`。

模型加载使用 Core ML 原生接口：

```swift
let configuration = MLModelConfiguration()
configuration.computeUnits = .all

guard let url = Bundle.main.url(
    forResource: "FeedCardDetector",
    withExtension: "mlmodelc"
) else {
    throw FeedCardRegionPredictorError.modelNotFound
}
let model = try MLModel(contentsOf: url, configuration: configuration)
```

预测输入使用：

```swift
let provider = try MLDictionaryFeatureProvider(dictionary: [
    "image": MLFeatureValue(pixelBuffer: pixelBuffer),
    "confidenceThreshold": MLFeatureValue(double: 0.15),
    "iouThreshold": MLFeatureValue(double: 0.30),
])
let output = try model.prediction(from: provider)
```

### 7.4 切换控制器模型分支

修改 `CaptureWindowController.swift`：

1. 将 `.model` 分支的 `MainPostRegionPredictor.predict` 替换为 `FeedCardRegionPredictor.predict`。
2. 将「默认只采用模型的 0/1 个结果」改为「最多展示 4 个模型候选」。
3. 将「主贴模型返回一个候选」改为按 `results.count` 记录实际数量。
4. 将诊断事件的 `sourceFile` 改为 `FeedCardRegionPredictor.swift`。
5. 保持 `handleAutoRegionEngineSuccess(results:...)` 不变。

旧 `MainPostRegionPredictor`、ONNX 模型和 ONNX Runtime 依赖可以先保留，用于回退和对照。Core ML 验收完成且没有其他调用后，再单独删除，避免在接入阶段同时扩大改动范围。

### 7.5 更新 E2E 图片入口

`MeactShotNoteApp.swift` 当前 `--e2e-main-post-model` 只序列化 `results.first`。新增或替换为：

```text
--e2e-feed-card-model /absolute/path/to/window-screenshot.png
```

JSON 必须保存全部候选：

```json
{
  "count": 2,
  "detections": [
    {
      "confidence": 0.98,
      "rectBottomLeftXYXY": [798.4, 386.8, 1995.2, 808.1]
    },
    {
      "confidence": 0.95,
      "rectBottomLeftXYXY": [798.4, 811.0, 1995.2, 1710.0]
    }
  ]
}
```

E2E 入口不得只写第一个矩形，否则无法证明 App 已支持多矩形。

## 八、测试与构建

### 8.1 StitcherKit 单元测试

新增：

```text
StitcherKit/Tests/StitcherKitTests/FeedCardModelContractTests.swift
```

至少覆盖：

1. 两行有效输出返回两个 `AutoRegionPickResult`。
2. 多个结果按置信度降序排列。
3. 超过 4 个结果时只返回前 4 个。
4. 额外 79 列全零时通过。
5. 任一附加列非零时失败。
6. 顶部或底部贴边框被删除。
7. 宽图和高图的 Letterbox 坐标可以正确还原。
8. 左上原点像素坐标只翻转一次，得到左下原点逻辑坐标。

运行：

```bash
cd <repo-root>
swift test --package-path StitcherKit --filter FeedCardModelContractTests
```

### 8.2 App 构建与资源检查

```bash
cd <repo-root>

xcodebuild \
  -project macosApp/MeactShotNote/MeactShotNote.xcodeproj \
  -scheme MeactShotNote \
  -configuration Debug \
  -derivedDataPath /tmp/note-screenshot-feed-card-build \
  CODE_SIGNING_ALLOWED=NO \
  PRODUCT_NAME=MeactShotNote \
  build

test -d \
  "/tmp/note-screenshot-feed-card-build/Build/Products/Debug/MeactShotNote.app/Contents/Resources/FeedCardDetector.mlmodelc"
```

`xcodebuild` 完成不等于模型已经进入 Bundle，必须单独执行资源目录检查。

### 8.3 同图比较

先生成 Python 参考结果：

```bash
cd <repo-root>/model-training/feed-card

.venv/bin/feed-card-predict \
  runs/feed_detect/v1/weights/best.mlpackage \
  /absolute/path/to/window-screenshot.png \
  --out /tmp/feed-card-reference.png \
  --conf 0.15 \
  --iou 0.30
```

再运行 App E2E 入口：

```bash
/tmp/note-screenshot-feed-card-build/Build/Products/Debug/MeactShotNote.app/Contents/MacOS/MeactShotNote \
  --e2e-feed-card-model \
  /absolute/path/to/window-screenshot.png
```

Python JSON 使用左上原点 `sourceBox`，App E2E 使用左下原点逻辑坐标。图片像素尺寸与目标逻辑尺寸相同时，比较前按以下方式转换：

```text
appX1 = pythonX1
appY1 = imageHeight - pythonY2
appX2 = pythonX2
appY2 = imageHeight - pythonY1
```

## 九、验收标准

### 9.1 多矩形能力

- 单元测试构造 2 个有效卡片时，结果数量必须为 2。
- 选择一张 Python 报告中 `accepted >= 2` 的真实窗口截图，App 必须展示至少 2 个编号矩形。
- 鼠标可以分别选择每个矩形。
- 数字键 1～4 可以选择对应候选。
- E2E JSON 中 `detections` 保存全部展示候选。

### 9.2 Core ML 与 Python 一致性

- 接受框数量一致。
- 两侧矩形可以一一匹配。
- 匹配框 IoU 不低于 0.98。
- 单边坐标差异不超过 2 个源图像素。
- 贴边框的接受或拒绝结论一致。
- App 不因重复 NMS 额外删除矩形。

### 9.3 App 行为

- 模型加载一次并在后续截屏中复用。
- 推理继续在现有后台队列执行，不阻塞覆盖层交互。
- 空结果不展示虚假候选。
- 模型错误沿用现有错误记录，并保留手动框选能力。
- `analysisOffset` 只在控制器中添加一次。
- 内置屏和外接屏都使用各自的图片像素与逻辑尺寸比例。

这些检查证明 Core ML 集成和多矩形交互符合工程合同，不替代 150 张 `manual_independent` 独立验证集的正式精度验收。

## 十、实施 TODO

- [ ] 复制并编译 `FeedCardDetector.mlpackage`。
- [ ] 新增 `FeedCardModelContract.swift`。
- [ ] 新增 `FeedCardRegionPredictor.swift`。
- [ ] 遍历 Core ML 返回的全部 N 行并校验 `[N,80]`。
- [ ] 最多返回 4 个完整 `AutoRegionPickResult`。
- [ ] 将控制器模型分支切换到 Core ML。
- [ ] 更新诊断文案，删除 0/1 和「一个候选」假设。
- [ ] 新增保存全部矩形的 E2E 图片入口。
- [ ] 完成 StitcherKit 单元测试。
- [ ] 完成 App 构建和 `.mlmodelc` Bundle 检查。
- [ ] 使用至少一张包含 2 个完整卡片的真实截图验证多矩形展示与选择。
- [ ] 完成 12 组真实环境截图验证。
