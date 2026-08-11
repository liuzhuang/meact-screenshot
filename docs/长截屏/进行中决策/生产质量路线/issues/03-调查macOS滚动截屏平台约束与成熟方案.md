# 调查 macOS 滚动截屏平台约束与成熟方案

Type: research
Status: resolved
Map: ../map.md

## Question

基于 Apple 官方文档、平台 API 规范和可核验的一手开源实现，长截屏在帧采集、滚动事件、位移估计、重复或缺失防护、固定内容、动态布局、失败拒绝和隐私方面有哪些硬约束与成熟做法？需要形成可与当前 `CaptureWindowController`、`ScrollCapturePlanner` 和 `ImageStitcher` 对照的方案证据，不使用产品宣传或二手文章替代事实。

## Answer

主采集应使用区域限定的 `SCStream` 建立连续帧时间线，`SCScreenshotManager` 只用于单帧兜底或最终补帧；滚动事件量只能作为方向和搜索先验，Vision 平移配准也只能作为候选与交叉验证。重叠不足、候选歧义、多区域不一致、横向漂移或动态布局时必须拒绝当前帧且不前移最后已确认基准，连续失败后暂停或保存已确认前缀。常驻诊断默认只记录数值和状态，原始像素必须由用户主动选择并留在本地。

Apple 没有提供端到端延迟、帧必达率或 Vision 网页误配率，参考实现的阈值也不能直接照搬；这些空缺必须由本项目基准和真实失败样本补齐。

Research asset: [macOS 滚动截屏平台与成熟方案](../../../调研/macOS滚动截屏平台与成熟方案.md)，来源分支 `research/long-screenshot-platform-constraints@c84a5e81de2093c1261c269428392e49aaa8ffe7`。
