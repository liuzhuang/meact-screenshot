# Claude Code 自动拾取编码任务书

> 文档类型：编码任务书
>
> 状态：可开始实施
>
> 编写日期：2026 年 7 月 27 日
>
> 诊断基线：`codex/split-capture-quality-gates@012b7d1`
>
> 范围：自动拾取；不包含长截屏

本文是 Claude Code 的唯一执行入口，并授权修改本文列出的 Swift 源码、测试和必要说明文档。任务是修复当前分支在 X 详情页上的 Top-1 退化，同时保持无鼠标、无站点特判和本机分析边界。任务不是把候选数量直接改成 `1`，也不是恢复 `main` 的固定锚点。

`012b7d1` 只是形成诊断时的基线。执行时必须以当前工作区最新代码为准，不得为匹配本文执行 `reset`、`checkout`、`rebase` 或覆盖现有改动。若关键实现已经变化，先重新核对本文的代码事实和红色回归。

## 开始前必读

按顺序阅读：

1. [差异诊断与决策记录](2026-07-27-main与当前分支X效果差异诊断.md)
2. [当前实现](../正式文档/当前实现.md)
3. [主内容优先改进方案](改进方案.md)
4. [`CONTEXT.md`](../../../CONTEXT.md)
5. [ADR 0001](../../adr/0001-vision-auto-region-pick.md)
6. [ADR 0003](../../adr/0003-independent-capture-quality-gates.md)
7. 仓库根目录的 [`AGENTS.md`](../../../AGENTS.md)

权威顺序分为三层：

1. 当前源码和可运行测试描述「现在实际怎样」。
2. 本任务书描述「本轮需要改成怎样」和逐例验收条件。
3. ADR 0003 描述尚未改变的正式发布门禁。

不得用当前 Top-4 行为否定本任务目标，也不得用本任务书静默修改 ADR。文档与代码事实冲突时，以代码为事实并在交付说明中列出差异。

## 任务目标

完成后应满足：

1. 单一详情页优先一次找到完整主内容。
2. 两张现有历史 X fixture 的 Top-1 都是可直接使用的完整主帖。
3. 单一详情页最终只展示 `1` 个候选；没有可靠主内容时返回 `0` 个并保留手动框选。
4. 内部原始提议可以重叠，最终可见候选不得重叠或互相包含。
5. 长连续空白不能单独成为候选，也不能让不完整面板进入 Top-1。
6. 资格独立判断；通过资格后，同主体代表选择、冲突压制和最终排序使用同一 `score`。
7. 候选算法不读取实际鼠标、固定顶部锚点、URL、域名、产品名或页面专属短语。
8. 应用与评测继续共用 `AutoRegionEngine`。
9. 自动拾取与长截屏继续独立验证、独立报告。
10. 不降低现有负例要求，不用增加弱候选换取 Top-4 召回。

测试仍应以 `limit = 4` 或 `AutoRegionEngine.defaultLimit` 调用公开入口。单主体只返回 `1` 个必须来自资格、同主体合并和冲突压制，不能来自把调用上限改成 `1`。

## 非目标

- 不重写截屏窗口、上传和长截屏流程。
- 不接入浏览器 DOM、JavaScript、远程调试端口或浏览器扩展。
- 不调用云端模型，不训练自定义模型。
- 不新增第三方依赖。
- 不增加 X、GitHub、MDN、Wikipedia 等网站专用配置。
- 不把未经校准的规则分展示为概率。
- 不新增生产截图、OCR 文本、URL 或窗口标题日志。
- 不在没有锁定样本时实现第二候选的分差阈值。
- 不在覆盖层隐藏 Engine 仍然返回的错误或重叠候选。
- 不自动提交、不推送，除非操作者另行明确要求。

## 必须保留的行为

- 鼠标只用于确定目标屏幕和源窗口，不进入 `AutoRegionEngine`。
- 无候选、分析失败或超时时继续回到手动框选。
- 鼠标确认候选后仍进入可调整选区。
- 数字键确认语义不因本任务改变。
- ScreenCaptureKit、Vision 和本地像素分析继续在本机执行。
- 候选上限不能作为首个修复；`AutoRegionEngine.minimumConfidence` 按阶段 2 的唯一资格入口要求处理。
- 非自动拾取的现有测试和行为不应因本任务改变。

## 预期修改范围

优先限制在：

- `StitcherKit/Sources/StitcherKit/AutoRegionPicker.swift`
- `StitcherKit/Sources/StitcherKit/AutoRegionEngine.swift`
- `StitcherKit/Sources/StitcherKit/AutoRegionBackgroundSegmenter.swift`
- `StitcherKit/Tests/StitcherKitTests/AutoRegionPickerTests.swift`
- `StitcherKit/Tests/StitcherKitTests/AutoRegionEngineTests.swift`
- `StitcherKit/Tests/StitcherKitTests/AutoRegionImageTests.swift`

只有在最终候选仍可能重叠或交互语义必须调整时，才修改：

- `macosApp/MeactShotNote/MeactShotNote/CaptureWindowController.swift`
- `macosApp/MeactShotNote/MeactShotNote/SelectionOverlayView.swift`

以下发布决策文件不在本编码任务的修改范围；需要改变正式发布门禁时停止并请求单独授权：

- `CONTEXT.md`
- `docs/adr/0003-independent-capture-quality-gates.md`

不要顺手修改长截屏、上传、设置页或其他无关文件。设置页过期文案可以单独列为后续任务。

## 执行顺序

### 阶段 0：确认基线与工作区

1. 运行 `git status --short --branch`。
2. 记录当前分支、`HEAD` 和 `main`。
3. 保留已有文档和代码改动，不覆盖其他会话的文件。
4. 确认以下原图存在：

```text
StitcherKit/Tests/StitcherKitTests/TestImages/AutoRegion/x-status-detail.png
StitcherKit/Tests/StitcherKitTests/TestImages/AutoRegion/x-yetone-status-short.png
```

这两个文件当前被忽略。缺失时应停止真实图片结论，向操作者请求原图；不得只运行会跳过的测试后继续宣称修复。

本机 `quality-dataset/` 中还存在多批历史 `locked`、`final-blind` 和根清单，其中部分仍使用旧的 `anchor` / `expectedRect` 结构。这些数据不能作为当前无锚点 `expectedRects` 契约的 `15 + 6` 发布门禁证据，也不得通过改名、改标签或移动目录凑成新门禁。

### 阶段 1：先建立会失败的 Top-1 回归

先修改测试，不修改算法。

#### 真实图片检查

为两张历史 X fixture 增加或改造严格回归：

- 直接断言 `candidates.first`。
- 不允许先扫描 Top-4 寻找匹配候选。
- 持久测试只断言候选数量和 Top-1 矩形。
- 候选来源和评分分项只允许通过临时 Debug 诊断或测试内部辅助输出观察，不能扩展生产公开 API，也不能写入生产日志。
- Top-1 必须覆盖人工标注的完整主帖。
- 单一详情页最终候选数必须等于 `1`。

这两张历史 fixture 都是 `3456 × 1976` 物理像素、`1728 × 988` 屏幕逻辑点，`backingScaleFactor = 2`。新检查必须先把输入尺寸、候选和标注统一换算为屏幕逻辑点，再复用 `CaptureQualityMetrics.matchesUsableRegion(..., edgeTolerance: 8)` 的四边语义：

- 四条边的误差都不得超过 `8` 个逻辑点，也就是这两张 fixture 上的 `16` 个源图像素。
- 不得沿用当前 `100` 像素容差。
- 不得保留 `IoU >= 0.5` 作为本次 Top-1 检查的兜底。
- 必须同时打印四边最大误差，便于区分「主体完整」与「只覆盖部分主帖」。

当前短帖第 3 个候选即使被简单重排到第一名，其上下边仍分别相差约 `43`、`46` 个源图像素，必须继续失败。该约束用于防止「只重排、不补全边界」获得表面通过。

现有 Top-4 任一命中检查可以保留为兼容诊断，但必须与 Top-1 检查使用不同测试名称和失败信息。

#### 纯逻辑检查

至少增加以下小型测试：

1. 高置信度贴底面板包含长空白时不能排在完整主体前。
2. 同主体紧凑框、扩展框和贴底框只保留一个代表。
3. 最终候选不存在正面积交集。
4. 最终候选不存在包含关系。
5. 去重代表与最终排序使用同一个分数。
6. 替换 OCR 文字但保持矩形几何不变时，最终候选不变。
7. 纯同色背景提示不能独立产生合格候选。

现有测试中：

- `testMultipleDistinctPostsProduceMultipleCandidates` 固化了旧的 `2–4` 候选目标，不能原样保留，也不能无说明删除。应拆成「合格提议归并为一个主体时返回 `1` 个」；只有存在明确双主体验收样本时才增加「两个独立主体返回 `2` 个」。
- `testUniqueMergesSubjectVariantsAt80PercentAreaOverlap` 固化了旧的 `80%` 规则，应替换为公开最终结果无正面积交集、无包含关系且同主体只保留一个代表。
- 保留并扩展「不使用窗口中心作为产品锚点」的检查，确认 `anchor`、`mouse` 或 `cursor` 不进入 `AutoRegionEngine` 和 `AutoRegionPicker`。

先运行并保存失败输出。没有红色检查，不进入算法修改。

### 阶段 2：增加资格检查与空白收紧

先解决错误候选能够进入排序的问题。

实现要求：

- 候选必须包含足够的 OCR 或视觉前景证据。
- 同色背景提示只能辅助收紧边界，不能独立让候选合格。
- 从 `bounds.minY` 开始的正文面板不能仅凭固定 `0.985` 进入候选。
- 检测无法由媒体或显著性解释的连续空白尾部。
- 能安全确定最后一组前景时，收紧到该前景或可信容器边缘。
- 无法安全收紧时，拒绝候选。
- 不切断主要文字行、媒体块或结构化数据区域。

优先修共享候选资格函数，不在每个生成分支重复加守卫。

资格检查必须在限制候选数量之前完成，并成为唯一的候选准入入口。当前 `AutoRegionEngine` 两个入口末尾的 `.filter { $0.confidence >= minimumConfidence }` 不能与新资格检查并存：

- 由 `AutoRegionPicker` 的共享路径完成资格判断，只返回合格候选。
- 删除 `AutoRegionEngine` 的两处旧 `confidence >= 0.6` 二次过滤。
- `minimumConfidence` 在确认没有真实调用方后删除；不要保留一个不再表达产品语义的公开常量。
- 改写当前依赖 `minimumConfidence` 的 Engine 测试，锁定「Engine 与 Picker 使用同一资格结果」，并证明候选不会仅因排序分低于 `0.6` 被隐式淘汰。

排序分只比较已经合格的候选，不能再次承担资格判断。

阶段完成条件：

- 两张历史 X fixture 中，空白候选不再进入 Top-1。
- 纯背景逻辑测试通过。
- Engine 不再执行独立的旧置信度准入。
- 不新增站点字符串。

### 阶段 3：统一代表选择和最终排序

当前问题是 `rankingScore → confidence 去重 → rankingScore`。改造后：

1. 候选资格与排序明确分开。
2. 合格候选只计算一套最终排序分。
3. 同主体分组选择代表时使用这套分数。
4. 冲突压制和最终排序继续使用这套分数。
5. `unique(...)` 不得重新按旧 `confidence` 排序。
6. 规则分命名为 `score`，不要称为成功概率。

最终排序至少应表达：

- 主体完整性。
- 页面内相对支配度。
- 前景内容占用。
- 视觉显著性。
- 内容列与可信边界一致性。
- 边界闭合程度。
- 连续空白、混合主体、导航和近整窗惩罚。

不要为通过 X 样本写入固定坐标、单站点专设比例或专用分数。通用归一化几何规则可以使用比例阈值，但必须由跨布局测试支撑。相对于窗口的位置只能作为连续、弱权重的通用特征，不能建立固定点，也不能把「包含固定点、距固定点更近」放在内容资格和主体完整性之前。

阶段完成条件：

- 当前三个 `confidence = 1.0` 的候选不再依靠原始 `confidence` 决定顺序。
- 完整主帖成为两张历史 X fixture 的 Top-1。
- 同主体只保留一个边界完整的代表。

### 阶段 4：限制最终可见候选

本轮只要求最终结果返回 `0` 或 `1` 个可见候选：

1. 分数最高的合格候选成为主候选。
2. 与主候选重叠、包含或共享主要前景证据的候选全部压制。
3. 不把候选裁成碎片。
4. 合格提议归并为一个主体时，只展示该主候选。
5. 没有合格主体时返回空数组。

内部 API 可以继续返回数组，避免扩大改动。第二候选只有在存在已标注的多主体产品样本和明确分差规则后才实施；本任务不为假设需求增加阈值。

阶段完成条件：

- 两张 X 详情页最终候选数都为 `1`。
- 覆盖层不存在重叠候选。
- `CaptureWindowController.first(where:)` 不再因重叠截获另一个候选。

### 阶段 5：消除页面字面内容依赖

当前代码仍读取：

- `@` 与中文时间单位。
- 「赞」「评论」「評論」。
- `相关`、`查看引用`、`发布你的回复`。

处理要求：

1. 先用几何结构测试覆盖相同行为。
2. 再删除主候选生成与排序对这些文字的依赖。
3. OCR 文本替换、语言变化后，候选矩形和顺序保持一致。
4. 不用另一批站点短语替换现有短语。

如一次删除会扩大风险，可保留旧函数作为不影响最终候选的临时兼容代码，但必须在交付说明中列出剩余调用方和后续删除条件。不得宣称已经完全通用。

### 阶段 6：评测与决策文档

保持以下指标分开：

- Top-1 主内容直接可用结果。
- 现有 Top-4 任一可用结果。
- 负例返回候选数。
- 单一详情页候选数量。
- 被空白资格拒绝的候选数量。
- 被同主体或冲突压制的候选数量。

在本任务的 `0/1` 输出契约下，Top-4 与 Top-1 的数值可能相同，但语义仍不同：Top-4 继续回答 ADR 0003 的「是否存在任一可直接使用区域」，Top-1 回答本任务的「首选是否为完整主内容」。数值相同不能表述为 ADR 已经升级。

不要把 IoU、平均分或综合分新增为发布门禁。IoU 可以继续作为边界诊断。

当前 ADR 0003 把 Top-1 设为诊断。代码修复完成后：

- 本任务的两张已曝光 X 原图必须把 Top-1 作为逐例硬验收。
- 是否把 Top-1 升级为全部锁定集的正式发布门禁，需要另行授权并在 ADR 中显式修改。
- 未修改 ADR 前，不得在交付说明中声称发布门禁已经改变。

## 验收命令

先运行最小检查：

```bash
swift test --package-path StitcherKit \
  --filter 'AutoRegionImageTests/testStatusDetailScreenshotPicksMainPost'

swift test --package-path StitcherKit \
  --filter 'AutoRegionImageTests/testShortStatusDetailScreenshotPicksMainPost'

swift test --package-path StitcherKit \
  --filter AutoRegionPickerTests

swift test --package-path StitcherKit \
  --filter AutoRegionEngineTests

swift test --package-path StitcherKit \
  --filter AutoRegionBackgroundSegmenterTests

swift test --package-path StitcherKit \
  --filter AutoRegionProductionAnalyzerTests
```

随后运行完整 Swift Package 测试：

```bash
scripts/run_stitcher_test.sh
```

完整 Swift Package 检查包含长截屏回归，只作为非阻塞回归扫描。自动拾取结论必须单独报告 focused tests；无关长截屏失败不能与自动拾取结果混成一个结论。

`scripts/tests/quality_eval_blind_gate_test.sh` 只检查评测器契约，不能证明算法效果。仅在任务确实修改评测器时运行并单独报告：

```bash
scripts/tests/quality_eval_blind_gate_test.sh
```

涉及 macOS 应用候选展示或点击处理时，再运行：

```bash
xcodebuild \
  -project macosApp/MeactShotNote/MeactShotNote.xcodeproj \
  -scheme MeactShotNote \
  -configuration Debug \
  -derivedDataPath /tmp/MeactShotNoteAutoPickBuild \
  CODE_SIGNING_ALLOWED=NO \
  build

scripts/macos_acceptance.sh
```

最后运行：

```bash
git diff --check
git status --short
```

不要运行长截屏质量数据来证明自动拾取正确。不要只报告「测试通过」，需要报告实际候选。

## 完成定义

完成状态分为两级：

1. 两张历史 X fixture 和通用结构检查满足下列条件，可以声明「代码实现完成」。
2. 用户本轮两张带覆盖层的效果图没有对应的无覆盖层原始输入；在补采并回放前，只能声明「同类问题已修，原现场未验证」，不能声明本轮两张现场截图均已修复。

以下条件全部满足才算完成：

- [ ] 两张历史 X fixture 的 Top-1 是完整主帖，四边误差均不超过 `8` 个逻辑点。
- [ ] 两张历史 X fixture 最终都只返回 `1` 个候选。
- [ ] 现有测试不再通过「跳过错误 Top-1、寻找后续匹配」证明首选正确。
- [ ] 贴底空白大面板不能成为 Top-1。
- [ ] 纯同色背景不能独立成为候选。
- [ ] Engine 与 Picker 共用唯一资格入口，不再执行旧 `confidence >= 0.6` 二次过滤。
- [ ] 同主体只保留一个代表。
- [ ] 最终可见候选无重叠、无包含关系。
- [ ] 代表选择和最终排序使用同一分数。
- [ ] 不使用实际鼠标或合成固定锚点。
- [ ] 不新增页面、域名或 OCR 短语特判。
- [ ] 文字替换不改变候选几何和顺序。
- [ ] 手动框选回退仍可用。
- [ ] 自动拾取与长截屏测试结果分别报告。
- [ ] `git diff --check` 通过。

## 停止条件

遇到以下情况应停止扩大修改并报告：

- 原始 X 回归图片缺失。
- 需要用户重新提供无覆盖层截图。
- 修复要求恢复鼠标或固定顶部锚点。
- 只有新增站点专用短语才能让样本通过。
- 非 X 通用样本出现明确退化，且无法用现有结构证据区分。
- 第二候选是否需要展示缺少真实产品样本。
- 需要修改上传、长截屏、权限或其他无关流程。
- 需要修改 `CONTEXT.md` 或 ADR 0003 才能继续。
- macOS Screen Recording 权限阻止真实运行验证。
- 新 Top-1 检查不能在旧代码上稳定失败，无法建立因果反馈。
- Top-1 提升但负例、现有 Top-4 或非 X 通用样本出现明确退化。

停止不代表删除已完成的安全改动。交付说明应区分已完成、未验证和被阻塞部分。

## 交付说明格式

Claude Code 最终说明至少包含：

1. 修改文件和每个文件的职责。
2. 每条验收命令和退出码。
3. 修复前红色测试的失败摘要。
4. 两张历史 X fixture 的「旧 Top-1 矩形、四边最大误差、候选数、重叠对数 → 新值」。
5. 非 X 样本、负例和完整 Swift Package 测试结果。
6. 跳过的测试、缺失的本地数据和未执行的人工验证。
7. macOS 应用构建与真实交互是否验证。
8. 剩余页面字面规则及其调用位置。
9. ADR 0003 保持未修改，并明确 Top-1 仍不是全局发布门禁。
10. `git diff --stat`、`git diff --check` 和工作区剩余未提交改动。
11. 用户本轮两张现场截图应标记为「已回放验证」或「同类问题已修，原现场未验证」，不得省略。

构建成功不能代替自动拾取效果验证，Top-4 通过不能代替 Top-1 直接可用。
