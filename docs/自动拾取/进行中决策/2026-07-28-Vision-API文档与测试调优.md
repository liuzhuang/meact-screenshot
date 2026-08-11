# Vision API 文档核对与测试调优

> 文档类型：进行中决策 / API 调研
>
> 日期：2026-07-28
>
> 适用文件：`StitcherKit/Tests/StitcherKitTests/VisionRequestTests.swift`
>
> 输入夹具：`TestImages/AutoRegion/x1.png`，3456 × 1976
>
> 资料范围：Apple Developer Documentation、Apple 示例代码说明、当前 Xcode SDK 头文件

## 结论

1. 五个请求中，只有 `VNRecognizeTextRequest` 和 `VNDetectRectanglesRequest` 提供请求专属调节参数。两个显著性请求只有 revision 可选；`VNDetectDocumentSegmentationRequest` 没有请求专属阈值。
2. Attention 的 `80%`、`58%` 和 `70%` 都是测试代码对热力图做的后处理阈值，不是 Apple API 参数。Apple 没有提供「把注意力框收紧到帖子卡片」的参数。
3. 当前测试最值得补充的是 `VNGenerateObjectnessBasedSaliencyImageRequestRevision2`。本机运行时支持 Revision 1、2，默认和当前 revision 都是 2；Revision 2 在 `x1.png` 上覆盖了更完整的中央内容列。
4. `VNDetectRectanglesRequest` 可以减少图片内部的小矩形，但不能通过参数得到完整帖子卡片。它检测投影矩形，不理解「作者、正文、媒体、时间、互动栏」组成的语义区域。
5. `VNDetectDocumentSegmentationRequest` 在网页截图上返回接近全图的文档区域，符合「含文字的矩形文档区域」定义，但不等价于帖子卡片识别。该结果适合作为行为记录，不适合作为帖子边界准确性门禁。
6. `VisionRequestTests` 应把「Apple 原始结果」和「项目后处理结果」分开验证。红框只可作为离线参考真值，不应绘制为 Apple API 返回值，也不应让单张截图上的后处理误差成为发布门禁。
7. Apple 显著性文章将热力值描述为 `[0, 1]`，但当前系统实测存在轻微越界。测试保留并记录原始值，只强制有限且非恒定，避免用截断值掩盖真实 API 返回。

## 核对环境

| 项目 | 当前环境 |
|---|---|
| macOS | 26.5.2，Build 25F84，arm64 |
| Xcode | 26.6，Build 17F113 |
| macOS SDK | 26.5 |
| Swift | 6.3.3 |
| Vision 输入 | `x1.png`，3456 × 1976 |

当前运行时 revision：

| 请求 | `supportedRevisions` | `defaultRevision` | `currentRevision` |
|---|---:|---:|---:|
| `VNRecognizeTextRequest` | `[1, 2, 3]` | 3 | 3 |
| `VNGenerateAttentionBasedSaliencyImageRequest` | `[1, 2]` | 2 | 2 |
| `VNGenerateObjectnessBasedSaliencyImageRequest` | `[1, 2]` | 2 | 2 |
| `VNDetectRectanglesRequest` | `[1]` | 1 | 1 |
| `VNDetectDocumentSegmentationRequest` | `[1]` | 1 | 1 |

运行时数据通过 `VNRequest.supportedRevisions`、`defaultRevision` 和 `currentRevision` 读取。[Apple 对 revision 属性的定义](https://developer.apple.com/documentation/vision/vnrequest)说明：`defaultRevision` 取决于应用链接的 SDK，`currentRevision` 表示运行时当前支持的 revision。为避免系统或 SDK 更新后测试含义变化，测试应显式设置 revision，并记录这三个值。

在线 DocC 类页面目前只在两个显著性请求的「Identifying Request Revisions」中列出 Revision 1；当前 SDK 头文件和运行时同时提供 Revision 2。Revision 2 的 SDK 说明为「提高准确度，降低延迟和内存占用」：

- `VNGenerateAttentionBasedSaliencyImageRequest.h:35-39`
- `VNGenerateObjectnessBasedSaliencyImageRequest.h:34-38`
- SDK 路径：`/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX26.5.sdk/System/Library/Frameworks/Vision.framework/Headers/`

因此，在线类页面不能单独作为 revision 完整性的依据；实现时还应核对当前 SDK 和运行时。

## 1. `VNRecognizeTextRequest`

### API 能力与参数

[官方类文档](https://developer.apple.com/documentation/vision/vnrecognizetextrequest)将该请求定义为在图像中查找并识别文字的图像分析请求，结果为 `VNRecognizedTextObservation`。

可调参数：

| 参数 | 官方含义 | 对当前测试的建议 |
|---|---|---|
| `revision` | 选择具体算法实现 | 显式使用 Revision 3；StitcherKit 最低 macOS 13，满足可用条件 |
| `recognitionLevel` | `.accurate` 优先准确率，`.fast` 优先速度 | 保持 `.accurate`；当前运行时 Revision 3 的 `.fast` 只报告 `en-US`，不支持 `zh-Hans` |
| `recognitionLanguages` | 按数组顺序设置语言优先级 | 保持 `["zh-Hans", "en-US"]`，并在执行前检查两种语言是否受支持 |
| `usesLanguageCorrection` | 启用语言校正 | 当前混合中英文夹具保留 `true`；实测开关不改变 51 条结果，不能把它当作中文准确率旋钮 |
| `automaticallyDetectsLanguage` | Revision 3 起自动检测语言 | 已知输入为简体中文加英文，保持 `false`，避免与显式语言优先级重复 |
| `customWords` | 给词法阶段补充领域词 | 当前 `RUPCM` 已正确识别，不需要增加 |
| `minimumTextHeight` | 相对图像高度的最小文字高度 | 当前准确率诊断显式设为 `0`，以最高分辨率保留全部小字；`0.02` 只适合作为降噪或性能实验 |
| `regionOfInterest` | 所有 `VNImageBasedRequest` 共有的归一化处理区域 | 原始 API 诊断保持全图，不能把参考红框直接设为 ROI |

[Recognizing Text in Images](https://developer.apple.com/documentation/vision/recognizing-text-in-images)给出以下边界：

- `.accurate` 使用神经网络按字符串和行分析文字；`.fast` 更接近传统 OCR。
- 中文在 `.accurate` 下通常返回整行或行片段，而不是逐词边界。
- 已知语言时应显式设置 `recognitionLanguages`；数组顺序表示优先级。
- 中文不支持语言校正及相关的 `customWords` 语言校正流程。
- 应通过 `supportedRecognitionLanguages()` 核对当前配置实际支持的语言。

当前夹具的只读参数比较：

| 配置 | observation 数 | 命中「温度」 | 命中正文「顺丰陆运 / 泡沫箱」 |
|---|---:|---:|---:|
| `minimumTextHeight = 0` | 51 | 是 | 2 行 |
| `minimumTextHeight = 0.008` | 51 | 是 | 2 行 |
| `minimumTextHeight = 0.012` | 51 | 是 | 2 行 |
| `minimumTextHeight = 0.016` | 51 | 是 | 2 行 |
| `minimumTextHeight = 0.02` | 48 | 是 | 2 行 |

`usesLanguageCorrection` 在当前夹具上设为 `true` 或 `false` 时，均返回 51 条 observation，文字列表和平均置信度相同。这与 Apple 对中文能力边界的说明一致。单次耗时受模型预热和系统调度影响，不作为结论。

### 当前测试的调优建议

最小修改：

1. 显式设置 `VNRecognizeTextRequestRevision3`。
2. 通过 `supportedRecognitionLanguages()` 断言 `zh-Hans` 和 `en-US` 可用，并用中文日志打印支持列表。
3. 设置 `automaticallyDetectsLanguage = false`；保留 `usesLanguageCorrection = true` 以覆盖混合英文，同时明确它对当前中文结果没有可测收益。
4. 将 `minimumTextHeight` 显式设置为 `0`，保持全分辨率准确率诊断；如另测性能，再单独比较 `0.02`。
5. 除「温度」外，再断言「顺丰陆运」「泡沫箱」「3°C」等正文片段，避免浏览器栏偶然出现「温度」也让测试通过。
6. 保留文字、置信度和边界日志；不对每一条 OCR 文字做完全相等断言，避免系统模型小版本变化造成无意义失败。

### See Also

以下列表来自 2026-07-28 默认 Swift 文档页的 `See Also > Text recognition`：

| 类型 | Apple 参考资料 | 与测试的关系 |
|---|---|---|
| 文章 | [Recognizing Text in Images](https://developer.apple.com/documentation/vision/recognizing-text-in-images) | 说明 `.fast`、`.accurate`、语言优先级、语言校正和中文边界，是本测试的主要参数依据 |
| 示例代码 | [Structuring recognized text on a document](https://developer.apple.com/documentation/VisionKit/structuring-recognized-text-on-a-document) | 演示在名片或收据中识别并结构化文字；适合未来增加真实文档夹具 |
| 示例代码 | [Extracting phone numbers from text in images](https://developer.apple.com/documentation/vision/extracting-phone-numbers-from-text-in-images) | 使用 `.fast`、关闭语言校正并缩小 ROI，以换取实时性能；不适合当前中文离线截图的准确率目标 |
| 示例代码 | [Locating and displaying recognized text](https://developer.apple.com/documentation/vision/locating-and-displaying-recognized-text) | 演示读取文字、置信度、归一化边界并绘制标注；与当前中间产物方向一致 |
| 符号 | [VNRecognizedTextObservation](https://developer.apple.com/documentation/vision/vnrecognizedtextobservation) | 包含文字位置和内容；`topCandidates(_:)` 最多返回 10 个候选 |

## 2. `VNGenerateAttentionBasedSaliencyImageRequest`

### API 能力与参数

[官方类文档](https://developer.apple.com/documentation/vision/vngenerateattentionbasedsaliencyimagerequest)将 Attention 定义为生成「人更可能关注哪里」的热力图。Apple 的[显著性裁剪文章](https://developer.apple.com/documentation/vision/cropping-images-using-saliency)说明，该模型由人眼注视数据训练，适用于缩略图裁剪和保留第一眼最醒目的内容。

请求专属可调项只有 revision：

- Revision 1：macOS 10.15 起可用。
- [Revision 2](https://developer.apple.com/documentation/vision/vngenerateattentionbasedsaliencyimagerequestrevision2)：macOS 14 起可用；当前 SDK 说明为提高准确度并降低延迟和内存占用。

继承的 `regionOfInterest` 可以限定分析区域，但将参考红框直接设为 ROI 只会把答案作为输入，不能证明 API 找到了红框。

返回结果：

- `VNSaliencyImageObservation.pixelBuffer` 是单通道浮点热力图。
- [VNSaliencyImageObservation](https://developer.apple.com/documentation/vision/vnsaliencyimageobservation)说明，实时结果为 64 × 64，延迟处理结果为 68 × 68。当前 `VNImageRequestHandler` 静态图片测试得到 68 × 68。
- Apple 文章将显著性值描述为 `[0, 1]`，数值越高表示越可能受到关注；当前运行时原始浮点值有轻微越界，测试不应先截断再验证。
- Attention 最多给出一个显著对象框；没有突出内容时，热力图会偏向图像中心。
- `salientObjects` [不保证排序](https://developer.apple.com/documentation/vision/vnsaliencyimageobservation/salientobjects)，不能假设第一项一定最重要。

当前夹具的原始返回：

| revision | 热力图 | 原始值最小 / 最大 | 显著对象数 | 原始框 `x, y, w, h` | 面积占比 |
|---|---|---:|---:|---|---:|
| Revision 1 | 68 × 68，`OneComponent32Float` | `-0.0182 / 0.4551` | 1 | `0.0313, 0.0640, 0.9418, 0.9350` | 0.8806 |
| Revision 2 | 68 × 68，`OneComponent32Float` | `0.0004 / 0.5053` | 1 | `0.1046, 0.1172, 0.6108, 0.8825` | 0.5390 |

Revision 2 明显减少了横向空白，但仍是人眼注意范围，不是帖子卡片语义边界。

### 当前测试的调优建议

1. 保留 Revision 1 兼容性测试和 Revision 2 当前系统测试。
2. 在每个测试中打印 `supportedRevisions`、`defaultRevision`、`currentRevision` 和实际 revision。
3. 增加热力图最小值、最大值、均值和有限值检查；当原值超出文章描述的 `[0, 1]` 时输出中文提示，不截断也不制造错误契约。
4. 记录当前静态图片的 68 × 68 返回，不把历史文章中的尺寸冻结成所有 future revision 的硬合约。
5. 对当前固定夹具断言 `salientObjects.count == 1`。
6. 保留 `80%` 和 `58%` 阈值图作为「项目后处理诊断」，但日志和文件名必须明确标为后处理结果。
7. 删除「调优阈值必须比 70% 更接近单张参考框」的发布性质断言，或将其降为日志。该断言只能证明对 `x1.png` 的拟合，不能证明 API 或通用算法准确。

### See Also

以下列表来自 `See Also > Saliency analysis`：

| 类型 | Apple 参考资料 | 与测试的关系 |
|---|---|---|
| 文章 | [Cropping Images Using Saliency](https://developer.apple.com/documentation/vision/cropping-images-using-saliency) | 定义 Attention 与 Objectness 的区别、热力图范围、框数量和裁剪用法，是显著性测试的主要依据 |
| 示例代码 | [Highlighting Areas of Interest in an Image Using Saliency](https://developer.apple.com/documentation/vision/highlighting-areas-of-interest-in-an-image-using-saliency) | 演示把热力图上采样、着色并叠加到原图；与当前 PNG 中间产物一致 |
| 符号 | [VNGenerateObjectnessBasedSaliencyImageRequest](https://developer.apple.com/documentation/vision/vngenerateobjectnessbasedsaliencyimagerequest) | 对照「人眼注意」与「前景物体」两种模型 |
| 符号 | [VNSaliencyImageObservation](https://developer.apple.com/documentation/vision/vnsaliencyimageobservation) | 定义热力图和显著对象集合 |

## 3. `VNGenerateObjectnessBasedSaliencyImageRequest`

### API 能力与参数

[官方类文档](https://developer.apple.com/documentation/vision/vngenerateobjectnessbasedsaliencyimagerequest)将 Objectness 定义为识别图像中最可能代表物体的区域。Apple 的显著性文章说明，该模型由前景分割物体训练，提供主物体的粗分割。

请求专属可调项同样只有 revision：

- Revision 1：macOS 10.15 起可用。
- [Revision 2](https://developer.apple.com/documentation/vision/vngenerateobjectnessbasedsaliencyimagerequestrevision2)：macOS 14 起可用；当前 SDK 说明为提高准确度并降低延迟和内存占用。

Objectness 最多可返回三个显著对象框。每个框带置信度，但 `salientObjects` 数组不保证顺序；需要排序时应显式按置信度或产品评分排序。

当前夹具的只读比较：

| revision | 热力图 | 原始值最小 / 最大 | 显著对象数 | 原始框 `x, y, w, h` | 面积占比 |
|---|---|---:|---:|---|---:|
| Revision 1 | 68 × 68，`OneComponent32Float` | `-0.0703 / 1.0127` | 1 | `0.2998, 0.3701, 0.3589, 0.3313` | 0.1189 |
| Revision 2 | 68 × 68，`OneComponent32Float` | `-0.0099 / 1.0166` | 1 | `0.3074, 0.2603, 0.3718, 0.6288` | 0.2338 |

Revision 1 主要覆盖四宫格媒体，Revision 2 覆盖更完整的中央内容列。两者仍不理解帖子结构，但 Revision 2 对当前输入更适合作为自动拾取的视觉证据。

### 当前测试的调优建议

1. 保留现有 Revision 1 测试。
2. 新增 macOS 14 可用性保护下的 Revision 2 测试，结构与 Attention Revision 2 测试一致。
3. Revision 2 产物使用独立文件名前缀，避免覆盖 Revision 1。
4. 增加热力图尺寸、像素格式、有限且非恒定检查，以及当前夹具的 `1...3` 个显著对象检查；值域越界只记录真实数值。
5. 不把 Objectness 框直接命名为「帖子框」；产物应命名为「物体显著性原始框」。
6. 若需要比较参考红框，记录 IoU、覆盖率和四边误差即可，不作为这组原始 API 测试的通过条件。

### See Also

以下列表来自 `See Also > Saliency analysis`：

| 类型 | Apple 参考资料 | 与测试的关系 |
|---|---|---|
| 文章 | [Cropping Images Using Saliency](https://developer.apple.com/documentation/vision/cropping-images-using-saliency) | 说明 Objectness 的训练目标、最多三个框及合并用法 |
| 示例代码 | [Highlighting Areas of Interest in an Image Using Saliency](https://developer.apple.com/documentation/vision/highlighting-areas-of-interest-in-an-image-using-saliency) | 说明热力图可视化方法 |
| 符号 | [VNGenerateAttentionBasedSaliencyImageRequest](https://developer.apple.com/documentation/vision/vngenerateattentionbasedsaliencyimagerequest) | 对照另一种显著性模型 |
| 符号 | [VNSaliencyImageObservation](https://developer.apple.com/documentation/vision/vnsaliencyimageobservation) | 定义共同的热力图和显著对象结果 |

## 4. `VNDetectRectanglesRequest`

### API 能力与参数

[官方类文档](https://developer.apple.com/documentation/vision/vndetectrectanglesrequest)将该请求定义为检测图像中的投影矩形区域，结果为 `VNRectangleObservation`。

可调参数：

| 参数 | 范围和默认值 | 当前测试值 | 说明 |
|---|---:|---:|---|
| `minimumAspectRatio` | `[0, 1]`，默认 `0.5` | `0.5` | 排除狭长小框，同时保留媒体网格和主要子图 |
| `maximumAspectRatio` | `[0, 1]`，默认 `1.0` | `1.0` | 显式固定，便于系统更新后复现 |
| `quadratureTolerance` | `[0, 45]`，默认 `30` | `20` | 截图中的矩形接近直角，减少形变较大的候选 |
| `minimumSize` | `[0, 1]`，默认 `0.2` | `0.10` | 比原 `0.08` 更严格，但仍允许观察主要子图 |
| `minimumConfidence` | `[0, 1]`，默认 `0` | `0.5` | 当前三个结果置信度均为 `1.0`，主要用于固定过滤契约 |
| `maximumObservations` | 默认 `1`；`0` 表示不限数量 | `4` | 从原来的 8 收紧，当前实际返回 3 个 |
| `revision` | 当前只有 Revision 1 | Revision 1 | 显式固定 |

参数定义来源：

- [minimumAspectRatio](https://developer.apple.com/documentation/vision/vndetectrectanglesrequest/minimumaspectratio)
- [maximumAspectRatio](https://developer.apple.com/documentation/vision/vndetectrectanglesrequest/maximumaspectratio)
- [quadratureTolerance](https://developer.apple.com/documentation/vision/vndetectrectanglesrequest/quadraturetolerance)
- [minimumSize](https://developer.apple.com/documentation/vision/vndetectrectanglesrequest/minimumsize)
- [minimumConfidence](https://developer.apple.com/documentation/vision/vndetectrectanglesrequest/minimumconfidence)
- [maximumObservations](https://developer.apple.com/documentation/vision/vndetectrectanglesrequest/maximumobservations)

当前夹具参数比较：

| 配置 | `minimumAspectRatio` | `quadratureTolerance` | `minimumSize` | `minimumConfidence` | `maximumObservations` | 结果 |
|---|---:|---:|---:|---:|---:|---|
| 调优前 | 0.12 | 30 | 0.08 | 0.35 | 8 | 5 个，包含媒体外框和图片内部小矩形 |
| 本次落地 | 0.5 | 20 | 0.10 | 0.5 | 4 | 3 个，保留媒体外框和两个主要子图 |
| 单外框候选 | 0.45 | 15 | 0.20 | 0.30 | 8 | 1 个，只保留四宫格媒体外框 |

单外框候选返回：

```text
confidence = 1.000
boundingBox = (x: 0.3172, y: 0.4012, width: 0.3041, height: 0.3105)
```

该框是媒体网格，不是完整帖子。参数收紧只能筛掉弱矩形，不能补出图像里没有明确矩形边缘的帖子上下边界。

### 当前测试的调优建议

本次测试选择中间配置：从 5 个收敛到 3 个，既能减少狭长噪声，又不会把 API 结果强行压成单个框。测试同时断言结果数不超过 `maximumObservations`，结果置信度不低于 `minimumConfidence`。

如果目标改为「只得到一个媒体外框证据」，可使用更严格的单外框候选：

```swift
request.revision = VNDetectRectanglesRequestRevision1
request.maximumObservations = 8
request.minimumConfidence = 0.30
request.minimumSize = 0.20
request.minimumAspectRatio = 0.45
request.maximumAspectRatio = 1.0
request.quadratureTolerance = 15
```

无论使用哪组参数，返回的仍是媒体几何矩形，而不是帖子语义框；参考红框不应用来给该请求设置 ROI 或伪装成返回值。

### See Also

截至 2026-07-28，默认 Swift 类页面没有 `See Also` 区块。页面中的 `Configuring Detection` 和 `Accessing the Results` 属于当前类型的 Topics，不属于 `See Also`。因此该项没有可枚举的 See Also 文章或符号。

## 5. `VNDetectDocumentSegmentationRequest`

### API 能力与参数

[官方类文档](https://developer.apple.com/documentation/vision/vndetectdocumentsegmentationrequest)将该请求定义为检测图像中包含文字的矩形区域。结果包含文档四边形的四个角和分割掩码。

该类没有请求专属阈值，只有：

- Revision 1。
- `results: [VNRectangleObservation]?`。
- 从 `VNImageBasedRequest` 继承的 `regionOfInterest`。
- 从 observation 获取的四角、边界和 `globalSegmentationMask`。

当前夹具返回：

```text
observation 数：1
confidence：0.000
boundingBox：(x: 0.0069, y: 0.0039, width: 0.9931, height: 0.9922)
mask：144 × 256，OneComponent32Float
```

结果接近整张浏览器截图。这不表示 API 失败；网页主体本身是一个几乎铺满图像、包含大量文字的矩形区域。`VNObservation` 的 SDK 注释还说明，当置信度对某类结果没有意义时，置信度不一定能表达几何准确性。因此这里只检查置信度位于 `[0, 1]`，不设置最低置信度门槛。

### 当前测试的调优建议

1. 显式设置 `VNDetectDocumentSegmentationRequestRevision1`。
2. 保留结果为空的合法分支。
3. 有结果时检查有限几何、与输入范围相交、掩码宽高大于 0，并确认掩码可以生成 PNG；不硬编码当前 144 × 256 尺寸或像素格式。
4. 对当前网页夹具只记录「接近全图」事实，不断言其接近帖子参考框。
5. 如果后续需要验证文档分割准确性，应另加真实收据、纸张或扫描件夹具，并标注文档四角；不要用社交网页截图代替文档测试。

### See Also

以下列表来自默认 Swift 页面 `See Also > Image sequence analysis`。该区块由 DocC 自动生成，内容主要属于人物分割和图像序列，不提供文档边界参数：

| 类型 | Apple 参考资料 | 与当前请求的关系 |
|---|---|---|
| 示例代码 | [Applying Matte Effects to People in Images and Video](https://developer.apple.com/documentation/vision/applying-matte-effects-to-people-in-images-and-video) | 演示人物语义分割掩码和图像混合；可参考掩码可视化，不用于文档边界调参 |
| 示例代码 | [Detecting human actions in a live video feed](https://developer.apple.com/documentation/CreateML/detecting-human-actions-in-a-live-video-feed) | 演示连续帧姿态和动作分类，与静态文档分割无直接关系 |
| 示例代码 | [Segmenting and colorizing individuals from a surrounding scene](https://developer.apple.com/documentation/vision/segmenting-and-colorizing-individuals-from-a-surrounding-scene) | 演示人物实例掩码和着色，与文档四角无直接关系 |
| 符号 | [VNStatefulRequest](https://developer.apple.com/documentation/vision/vnstatefulrequest) | 面向跨帧累积证据的抽象请求；当前请求不是状态请求 |
| 符号 | [VNGeneratePersonSegmentationRequest](https://developer.apple.com/documentation/vision/vngeneratepersonsegmentationrequest) | 生成人物整体遮罩，与文档遮罩仅共享「像素掩码」表现形式 |
| 符号 | [VNGeneratePersonInstanceMaskRequest](https://developer.apple.com/documentation/vision/vngeneratepersoninstancemaskrequest) | 生成人物实例遮罩，与文档检测目标不同 |
| 符号 | [VNSequenceRequestHandler](https://developer.apple.com/documentation/vision/vnsequencerequesthandler) | 处理连续图像序列；当前静态截图使用 `VNImageRequestHandler` 更合适 |

## 本次落地顺序

按收益和改动量排序：

1. **补充 Objectness Revision 2 测试。** Revision 1、2 现在分别输出日志、热力图和叠加图。
2. **显式固定全部请求的 revision。** 通用执行函数同时打印支持、默认、当前和实际 revision。
3. **增强显著性热力图检查。** 验证单通道浮点、有限且非恒定，并记录尺寸、最小值、最大值、均值和对象数量。
4. **收紧 OCR 测试含义。** 使用 Revision 3、`.accurate`、已知语言和全分辨率处理，并增加四个正文锚点。
5. **区分原始 API 与后处理。** Attention 的阈值收紧图保留为项目后处理诊断；参考红框不显示。
6. **收紧 Rectangle 参数。** 从 5 个候选减少为 3 个，不把媒体网格误称为帖子框。
7. **保持 Document 测试为行为记录。** 不增加不存在的阈值，不以帖子真值评价文档 API。

## 建议保留的测试边界

### 适合作为 XCTest 断言

- 请求执行成功，`results` 非 `nil`。
- 固定输入上的 OCR 关键正文命中。
- observation 置信度合法；OCR 边界位于归一化范围，矩形四角为有限值且包围盒与输入相交。
- 显著性热力图尺寸为正、像素格式可供当前后处理读取、数值有限且非恒定。
- 当前固定夹具的 Attention 显著对象数为 1。
- 当前固定夹具的 Objectness 显著对象数位于 1 到 3。
- 显式 revision 在当前 `supportedRevisions` 中。
- PNG 中间产物成功写入。

### 只适合作为诊断日志

- 单次执行耗时。
- 单张截图上的 Attention 阈值最优值。
- Apple 原始框与用户参考框的四边误差。
- 显著性原始值偏离 Apple 文章所述 `[0, 1]` 的幅度。
- Document 在网页截图上的边界覆盖率。
- 不同 revision 的 observation 置信度大小比较。

### 不应由这些 API 单独承诺

- 准确识别完整帖子卡片。
- 区分主帖和回复列表。
- 理解作者、正文、媒体、时间和互动栏的结构关系。
- 通过 Attention 请求参数把大框自动收紧为参考红框。

完整帖子区域仍需要 OCR 结构、矩形或显著性视觉证据及项目候选评分共同决定。五个 Vision 请求在 `VisionRequestTests` 中应保持「API 观测和证据验证」定位。

## 官方资料索引

- [VNRecognizeTextRequest](https://developer.apple.com/documentation/vision/vnrecognizetextrequest)
- [VNGenerateAttentionBasedSaliencyImageRequest](https://developer.apple.com/documentation/vision/vngenerateattentionbasedsaliencyimagerequest)
- [VNGenerateObjectnessBasedSaliencyImageRequest](https://developer.apple.com/documentation/vision/vngenerateobjectnessbasedsaliencyimagerequest)
- [VNDetectRectanglesRequest](https://developer.apple.com/documentation/vision/vndetectrectanglesrequest)
- [VNDetectDocumentSegmentationRequest](https://developer.apple.com/documentation/vision/vndetectdocumentsegmentationrequest)
- [Cropping Images Using Saliency](https://developer.apple.com/documentation/vision/cropping-images-using-saliency)
- [Recognizing Text in Images](https://developer.apple.com/documentation/vision/recognizing-text-in-images)
- [VNSaliencyImageObservation](https://developer.apple.com/documentation/vision/vnsaliencyimageobservation)
- [VNRequest](https://developer.apple.com/documentation/vision/vnrequest)
