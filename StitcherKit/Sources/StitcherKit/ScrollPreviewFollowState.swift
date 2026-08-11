import Foundation

/// 仅在已接受帧数增加时触发一次预览跟随，视图重绘或同帧状态更新不会反复滚到底部。
public struct ScrollPreviewFollowState {
    private var lastFrameCount = 0

    public init() {}

    /// 记录最新接受帧数，并且只对严格增长返回一次 `true`。
    public mutating func shouldScroll(frameCount: Int) -> Bool {
        guard frameCount > lastFrameCount else { return false }
        lastFrameCount = frameCount
        return true
    }

    /// 清除上一会话计数，使新会话第一帧可以触发跟随。
    public mutating func reset() {
        lastFrameCount = 0
    }
}
