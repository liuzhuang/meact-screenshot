# macOS 滚动截屏：平台约束与成熟方案

> 文档类型：调研证据
>
> 本文记录平台约束和可复核实现模式，不代表 MeactShotNote 已经选择或实现其中的目标方案。

> 研究日期：2026-07-26
> 范围：只讨论长截屏的采集、滚动观测、配准、拒绝/降级、隐私与诊断；排除自动拾取。
> 证据标准：Apple 官方文档/WWDC，以及本机直接可读源码。Snapzy 源码结论固定在提交 `3651df258799e61cd195eb740d14439851caaac2`，属于静态源码证据，不等于运行时质量证明。
>
> 下文 `SNAPZY_ROOT` 指 `/path/to/Snapzy`。

## 结论

1. **长截屏主采集应使用 `SCStream`，`SCScreenshotManager` 只适合作为单帧兜底或最终补帧。** 前者提供连续样本、时间线和帧状态；后者是异步的 one-off screenshot，没有“某个滚轮事件对应某一帧”的同步语义。
2. **`NSEvent` / `CGEvent` 的滚动量只能作为方向和搜索窗口先验，不能当作页面实际位移。** 输入事件可能以像素或行表达，精度依设备而异，还可能包含动量；最终滚动多少由接收事件的应用、滚动容器和当前边界决定。
3. **Vision 平移配准是候选位移，不是正确性证明。** 它只解决两张相似图像的平移对齐；重复纹理、固定元素、动画和异步重排都可能让它返回“数值合理但语义错误”的位移。
4. **生产方案必须“无法确认就拒绝当前帧”，并保留最后已确认前缀。** 不足重叠、候选歧义、多区域不一致、横向漂移或动态布局都不应强拼；连续失败后暂停，允许用户减速重试或保存已确认结果。
5. **默认诊断只记录数值和状态，不记录屏幕像素、窗口标题或正文。** 原始帧仅在用户明确选择、本地保存、可见告知的诊断流程中出现。

## 1. `SCScreenshotManager` 与 `SCStream`

| 维度 | `SCScreenshotManager` | `SCStream` | 对长截屏的含义 |
| --- | --- | --- | --- |
| 采集语义 | Apple 定义为从流内容中异步取得**单帧**；WWDC23称其为 one-off capture。[SCScreenshotManager](https://developer.apple.com/documentation/screencapturekit/scscreenshotmanager)、[WWDC23 10:16 起](https://developer.apple.com/videos/play/wwdc2023/10136/?time=616) | `startCapture` 后持续通过 `SCStreamOutput` 交付 `CMSampleBuffer` 及帧元数据。[SCStream](https://developer.apple.com/documentation/screencapturekit/scstream)、[SCStreamOutput](https://developer.apple.com/documentation/screencapturekit/scstreamoutput) | 需要观察滚动过程时，连续流是主时间线；单帧接口没有事件到帧的绑定保证。 |
| 帧节奏 | 每次调用等待一个异步结果；官方资料未给请求到结果的固定时延 SLA。[captureImage](https://developer.apple.com/documentation/screencapturekit/scscreenshotmanager/captureimage%28contentfilter%3Aconfiguration%3Acompletionhandler%3A%29) | `minimumFrameInterval` 是**期望的最小更新间隔**，即最大请求帧率，不是必达帧率。[minimumFrameInterval](https://developer.apple.com/documentation/screencapturekit/scstreamconfiguration/minimumframeinterval) | 不能按“滚一下、等固定毫秒、截一张”推导无遗漏；应以实际到达帧和视觉变化决定提交。 |
| 背压与丢帧 | API 不暴露连续表面池；应观测单次请求延迟和失败。 | `queueDepth` 默认 3、不可超过 8；加深队列增内存，也可能增加延迟。[queueDepth](https://developer.apple.com/documentation/screencapturekit/scstreamconfiguration/queuedepth) Apple 进一步说明：处理一帧应不超过 `minimumFrameInterval`；表面释放应在约 `minimumFrameInterval × (queueDepth - 1)` 的预算内，否则会停顿并漏掉新帧。[WWDC22 22:25 起](https://developer.apple.com/videos/play/wwdc2022/10155/?time=1345) | 回调中不要做重拼接或长期持有 pixel buffer；快速复制/转交后释放，重活放到有界串行队列。 |
| 帧可用性 | 成功返回单帧或错误。 | `SCFrameStatus` 区分 `complete`、`idle`、`blank`、`started`、`suspended`、`stopped`；只有 `complete` 明确表示成功生成新帧。[SCFrameStatus](https://developer.apple.com/documentation/screencapturekit/scframestatus) | 拼接输入只接纳 `complete`；其他状态计数并等待/降级，不能当成新内容。 |

### 方案选择

- **主路径：** 一个区域限定的 `SCStream`，仅接收完整帧；使用有界 latest-frame ring，拼接请求串行执行并合并积压，只保留最新待处理请求。
- **兜底：** 流未启动、饥饿或失败时，可调用一次 `SCScreenshotManager`/现有 still capture 补取当前视口，但必须经过与流帧相同的尺寸归一化和配准拒绝门槛。
- **禁止假设：** “30 fps 配置”不等于每 33 ms 必有一张可用帧；“截图调用返回”也不说明返回帧正好处于滚动结束时刻。

直接可读的参考实现采用同一策略：Snapzy 的流源在
`SNAPZY_ROOT/Snapzy/Services/Capture/ScrollingCapture/ScrollingCaptureFrameSource.swift:46-54,83-129`
启动区域 `SCStream`、拒绝非 `complete` 帧并限速发布；ring 和 latest-only 调度分别见
`SNAPZY_ROOT/Snapzy/Services/Capture/ScrollingCapture/ScrollingCaptureFrameRing.swift:26-60`、
`SNAPZY_ROOT/Snapzy/Services/Capture/ScrollingCapture/ScrollingCaptureCommitScheduler.swift:54-112`；流无可用新帧时才走 still fallback，见
`SNAPZY_ROOT/Snapzy/Services/Capture/ScrollingCapture/ScrollingCaptureCoordinator.swift:976-1057`。

## 2. 滚轮事件不是页面实际位移

Apple 的 API 已经显示出三层不确定性：

- `NSEvent.scrollingDeltaY` 在精确设备上可按返回量滚动；非精确设备需要由接收方乘以自己的行高/行距。[scrollingDeltaY](https://developer.apple.com/documentation/appkit/nsevent/scrollingdeltay)
- `hasPreciseScrollingDeltas` 明确区分粗粒度鼠标与精确触控板；`momentumPhase` 表明一次 flick 可继续产生逐渐衰减的事件流。[hasPreciseScrollingDeltas](https://developer.apple.com/documentation/appkit/nsevent/hasprecisescrollingdeltas)、[momentumPhase](https://developer.apple.com/documentation/appkit/nsevent/momentumphase)
- `CGEvent` 可用 line 或 pixel 作为事件单位；Apple 只说 pixel 事件被“大多数应用”解释为平滑滚动，并警告大值的结果取决于处理事件的应用。[CGScrollEventUnit](https://developer.apple.com/documentation/coregraphics/cgscrolleventunit)、[CGEventCreateScrollWheelEvent](https://developer.apple.com/documentation/coregraphics/cgeventcreatescrollwheelevent)

因此，事件量是**输入意图**，不是**输出观测**。嵌套滚动容器、到达边界、弹性回弹、缩放、应用自定义 `scrollWheel(with:)`、惰性渲染和动态插入内容，都会让页面像素位移与事件量不相等。

正确用法：

- 用事件判断大致方向、是否发生滚动、候选位移搜索中心；
- 用相邻图像的重叠内容确认真实位移；
- 将 `observedDeltaPixels / inputDelta` 只作为诊断信号，不能作为拼接通过门槛；
- 一旦视觉证据与事件先验冲突，以视觉拒绝为准，不按事件量裁切。

Snapzy 也是将事件量累计后作为先验，并对非精确设备使用经验倍率，而不是直接裁图：
`SNAPZY_ROOT/Snapzy/Services/Capture/ScrollingCapture/ScrollingCaptureCoordinator.swift:451-505`。这证明该模式可实现，但倍率 `18` 是项目经验值，不是 macOS 的通用换算常数。

## 3. Vision 平移配准的能力边界

`VNTranslationalImageRegistrationRequest` 计算两图的平移对齐，并返回
`VNImageTranslationAlignmentObservation.alignmentTransform`。[请求](https://developer.apple.com/documentation/vision/vntranslationalimageregistrationrequest)、[结果](https://developer.apple.com/documentation/vision/vnimagetranslationalignmentobservation/alignmenttransform)
Apple 的示例同时强调：输入应是同一场景的两张相似图像，**内容越相似，对齐越好**；透视变化需要另一个 homographic request。[Aligning Similar Images](https://developer.apple.com/documentation/vision/aligning-similar-images)

由 API 模型可推出以下边界：

- 平移请求不建模局部重排、缩放、旋转、透视或多个独立运动层；
- 重复列表项/网格可形成多个同样合理的平移峰；
- 固定 header/footer 会提供强烈的“零位移”证据，压过真正滚动区域；
- 动画、视频、懒加载和异步布局使两帧不再满足“同一场景仅平移”；
- 不能只信 `VNObservation.confidence`：Apple 说明 `1.0` 也可能表示该 observation 不支持或没有为 confidence 赋予含义。[confidence](https://developer.apple.com/documentation/vision/vnobservation/confidence)

推荐把 Vision 放在**交叉验证/恢复路径**：

1. 先裁掉已识别的固定带和边缘无效区域；
2. 对全宽、内缩、居中等多个内容区域分别配准；
3. 要求多个区域的位移聚类一致、横向漂移足够小、垂直位移仍保留最低重叠；
4. 再用像素多带评分验证该位移；
5. Vision 与像素最佳候选冲突、候选间距过小或残差过大时，拒绝，不取平均。

Snapzy 的对应源码是
`SNAPZY_ROOT/Snapzy/Services/Capture/ScrollingCapture/ScrollingCaptureStitcher.swift:1463-1603`（三类裁剪区域、位移聚类、横向漂移和最大位移拒绝）以及
`SNAPZY_ROOT/Snapzy/Services/Capture/ScrollingCapture/ScrollingCaptureStitcher.swift:1304-1391`（像素阈值、强匹配带、Vision 一致性和 runner-up 歧义拒绝）。

## 4. 失败场景的拒绝与降级

| 场景 | 识别信号 | 必须采取的行为 |
| --- | --- | --- |
| 重叠不足 / 滚动过快 | 候选位移后剩余 overlap 低于下限；像素多带样本不足 | 拒绝当前帧；`lastAcceptedFrame` 不前移；提示减速；后续帧仍与最后成功帧对齐。 |
| 重复纹理 | 最佳候选与远处 runner-up 分数接近，且对应位移差大 | 标为 ambiguous 并拒绝，不能任选最低分。 |
| 固定元素 | 同位置顶部/底部/侧边长期低差异，而内容区在动 | 固定带不参与配准；输出中 header/footer 只保留一次；若剩余有效宽高不足则拒绝。 |
| 动画 / 异步布局 | 多带最差残差或方差高；不同 Vision 区域位移分散；横向漂移异常 | 拒绝当前帧。连续失败后暂停自动滚动，允许手动减速恢复或保存已确认前缀。 |
| 到达底部 | 帧差接近零、无强 Vision 位移、没有可信非零候选 | 记为 `noMovement/likelyBoundary`，停止而不重复追加尾帧。 |
| 流饥饿 / 停止 | 帧间 gap、非 complete 状态、stream error、ring 无新序号 | 暂停或尝试一次 still fallback；兜底帧仍需配准门槛，失败则跳过。 |

参考实现的关键不变量可从 Snapzy 直接验证：

- 只有接受 append 后才更新 `lastRaster`：`SNAPZY_ROOT/Snapzy/Services/Capture/ScrollingCapture/ScrollingCaptureStitcher.swift:512-571`。
- 最低 overlap 搜索边界和像素多带评分：`SNAPZY_ROOT/Snapzy/Services/Capture/ScrollingCapture/ScrollingCaptureStitcher.swift:948-989,1142-1221`。
- runner-up 歧义拒绝：`SNAPZY_ROOT/Snapzy/Services/Capture/ScrollingCapture/ScrollingCaptureStitcher.swift:1350-1391`。
- 固定带在方向确定后锁定：`SNAPZY_ROOT/Snapzy/Services/Capture/ScrollingCapture/ScrollingCaptureStitcher.swift:386-405,529-535`。
- 失败进入“无法对齐/暂停”，而不是强拼：`SNAPZY_ROOT/Snapzy/Services/Capture/ScrollingCapture/ScrollingCaptureCoordinator.swift:700-752`；自动滚动的 stop/finish 降级见 `SNAPZY_ROOT/Snapzy/Services/Capture/ScrollingCapture/ScrollingCaptureCoordinator.swift:1453-1464`。

这些阈值只能作为策略参考，不能原样当作本项目生产阈值；它们依赖截图尺寸、内容类型和测试语料。

## 5. 平台约束导出的最小生产指标

| 指标 | 定义 | 用途 |
| --- | --- | --- |
| `complete_frame_ratio` | `SCFrameStatus.complete / 全部 screen callbacks` | 发现流停顿、blank/idle/suspended 增长。 |
| `inter_complete_frame_gap_ms_p95/p99/max` | 相邻完整帧时间差 | 直接观察“配置帧率”和真实可用帧之间的差距。 |
| `commit_frame_age_ms_p95/p99` | 提交时刻减帧采集时间 | 防止拼接过期帧。 |
| `frame_processing_budget_violation_rate` | 处理时间 `> minimumFrameInterval` 的帧占比 | 对应 Apple 的延迟预算。 |
| `surface_hold_budget_violation_rate` | 持有 sample/pixel buffer 时间 `> minimumFrameInterval × (queueDepth - 1)` 的占比 | 对应 Apple 的表面池耗尽/丢帧风险。 |
| `still_fallback_rate` | still fallback 提交数 / 全部提交数 | 判断流路径是否稳定；升高应告警。 |
| `alignment_reject_rate{reason}` | 按 insufficient-overlap、ambiguous、dynamic、horizontal-drift、dimension-mismatch 分类 | 拒绝是安全机制，必须分原因，不能只看总失败率。 |
| `vision_region_agreement` / `vision_delta_spread_px` | Vision 多裁剪区域的同簇数量与位移极差 | 识别重复纹理和动态布局。 |
| `candidate_runner_up_margin` | 次优与最佳候选总分差 | 量化歧义；必须结合位移差使用。 |
| `accepted_delta_vs_input_prior_error_px` | 接受位移与事件先验的绝对差 | 只做诊断，不能单独判错。 |
| `baseline_advance_on_reject` | 被拒帧导致基准前移的次数 | **硬指标必须为 0。** |
| `raw_pixel_diagnostic_count` | 默认诊断中包含屏幕像素/图片的次数 | **硬指标必须为 0。** |

离线生产门禁必须用有真值的语料计算：

- 输出高度误差、重复行率、遗漏行率；
- 全图 exact/overall accuracy、MAE；
- 接缝附近的 seam MAE；
- 分场景通过率：常规/变速、小步进、重叠不足、重复纹理、固定 header/footer、动画、懒加载、缩放与不同显示倍率。

Snapzy 的现有 benchmark 已实现 exact accuracy、overall accuracy、MAE、seam MAE 和高度一致性，见
`SNAPZY_ROOT/scripts/swift-tools/scrolling-capture-accuracy/scrolling-capture-accuracy-metrics.swift:10-48`
及
`SNAPZY_ROOT/scripts/swift-tools/scrolling-capture-accuracy/scrolling-capture-accuracy-benchmark.swift:106-144`；但其当前语料只有 clean regular/variable、sticky header/footer、small steady 四类合成 case（同文件 `24-65`），不能证明重复纹理、动态布局或快速滚动的生产质量。

## 6. 隐私与诊断原则

- 首次使用需由系统授予 Screen Recording 权限；Apple 的 ScreenCaptureKit 示例明确说明首次运行会出现该授权。[Apple 示例](https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-in-macos)
- 能使用系统内容选择器时，应让用户控制捕获的 app/display/window；Apple 明确要求优先使用共享的系统 picker。[SCContentSharingPicker](https://developer.apple.com/documentation/screencapturekit/sccontentsharingpicker)、[shared](https://developer.apple.com/documentation/screencapturekit/sccontentsharingpicker/shared)
- 采集应尽早限定到用户选择的区域，并用 `SCContentFilter` 排除本应用窗口/浮层；不要为了长截屏默认保留全屏帧。
- 常驻日志只写枚举、计数、耗时、尺寸、分数和匿名会话 ID。Apple 建议限制日志为静态字符串和数字，对敏感动态值使用 private/hash，而不是标为 public。[Generating Log Messages](https://developer.apple.com/documentation/os/generating-log-messages-from-your-code)、[OSLogPrivacy](https://developer.apple.com/documentation/os/oslogprivacy)
- 原始帧诊断必须是用户主动触发、本地保存、明确展示路径和内容、可随时删除；默认运行和自动遥测不得写盘或上传原图。

## 7. 仍不确定、必须实测的事项

1. Apple 没有为 `SCScreenshotManager` 或 `SCStream` 给出固定端到端延迟、帧必达率或不同硬件上的抖动上限；需要在支持的 macOS/芯片/分辨率组合上测 p95/p99。
2. macOS 无法从跨应用滚轮事件直接读取目标页面的真实 scroll offset；真实位移只能从像素或目标应用自己的语义接口观测。本方案选择像素观测。
3. Apple 没有发布 Vision 在重复列表、动态网页和固定元素占比变化下的误配率；必须用本项目真实失败样本建立 corpus。
4. Snapzy 提供的是可复核的防御性实现模式，不是独立生产背书；尤其缺少重复纹理、动画、懒加载、极低重叠和真实应用矩阵的公开 benchmark 证据。
