import CoreGraphics

/// 一次待提交帧的滚动先验，单位为物理像素；该值只用于视觉搜索，不直接决定拼接高度。
public struct ScrollCaptureRequest: Equatable {
    public let physicalOffset: Double
    public let applySuddenDropProtection: Bool

    public init(physicalOffset: Double, applySuddenDropProtection: Bool) {
        self.physicalOffset = physicalOffset
        self.applySuddenDropProtection = applySuddenDropProtection
    }
}

/// 累计滚轮逻辑点并按目标屏幕倍率换算；超过选区高度阈值才采帧，单次先验上限为选区的 55%。
public struct ScrollCapturePlanner {
    public static let maximumCaptureStepRatio: CGFloat = 0.55

    public private(set) var totalScrollDeltaY: CGFloat
    public private(set) var lastCapturedScrollDeltaY: CGFloat

    public init(totalScrollDeltaY: CGFloat = 0, lastCapturedScrollDeltaY: CGFloat = 0) {
        self.totalScrollDeltaY = totalScrollDeltaY
        self.lastCapturedScrollDeltaY = lastCapturedScrollDeltaY
    }

    /// 清零累计滚动量和已消费水位，开始新的长截屏会话。
    public mutating func reset() {
        totalScrollDeltaY = 0
        lastCapturedScrollDeltaY = 0
    }

    /// 把精确触控板点数或离散滚轮刻度累计为逻辑点，并在达到阈值时给出物理像素请求。
    public mutating func recordScroll(
        deltaYPoints: CGFloat,
        hasPreciseScrollingDeltas: Bool,
        selectionHeight: CGFloat,
        scale: CGFloat
    ) -> ScrollCaptureRequest? {
        var adjustedDeltaY = deltaYPoints
        if !hasPreciseScrollingDeltas {
            adjustedDeltaY *= 18
        }

        let dyPhysical = adjustedDeltaY * scale
        if dyPhysical < 0 {
            totalScrollDeltaY += abs(dyPhysical)
        } else if dyPhysical > 0 {
            totalScrollDeltaY = max(lastCapturedScrollDeltaY, totalScrollDeltaY - abs(dyPhysical))
        }

        return captureRequest(selectionHeight: selectionHeight, scale: scale)
    }

    /// 当未消费滚动超过选区 38% 时生成常规采帧请求，并启用位移突降保护。
    public func captureRequest(selectionHeight: CGFloat, scale: CGFloat) -> ScrollCaptureRequest? {
        let remaining = totalScrollDeltaY - lastCapturedScrollDeltaY
        guard remaining >= captureThreshold(selectionHeight: selectionHeight, scale: scale) else {
            return nil
        }

        return ScrollCaptureRequest(
            physicalOffset: Double(cappedOffset(remaining, selectionHeight: selectionHeight, scale: scale)),
            applySuddenDropProtection: true
        )
    }

    /// 结束时只要剩余至少 8 个物理像素便生成尾帧请求，并关闭突降保护以保留真实短尾。
    public func tailCaptureRequest(selectionHeight: CGFloat, scale: CGFloat) -> ScrollCaptureRequest? {
        let remaining = totalScrollDeltaY - lastCapturedScrollDeltaY
        guard remaining >= 8 else { return nil }

        return ScrollCaptureRequest(
            physicalOffset: Double(cappedOffset(remaining, selectionHeight: selectionHeight, scale: scale)),
            applySuddenDropProtection: false
        )
    }

    /// 仅按拼接器确认的安全位移推进已消费水位，未确认部分继续留给后续帧。
    public mutating func markCaptured(consumedOffset: Double) {
        let consumedOffset = CGFloat(consumedOffset)
        guard consumedOffset > 0 else { return }
        lastCapturedScrollDeltaY = min(totalScrollDeltaY, lastCapturedScrollDeltaY + consumedOffset)
    }

    /// 将选区高度的采帧比例阈值换算为物理像素。
    private func captureThreshold(selectionHeight: CGFloat, scale: CGFloat) -> CGFloat {
        max(32, selectionHeight * scale * 0.38)
    }

    /// 将单次搜索先验限制为选区物理高度的 55%，保留足够重叠供视觉匹配。
    private func cappedOffset(_ offset: CGFloat, selectionHeight: CGFloat, scale: CGFloat) -> CGFloat {
        let threshold = captureThreshold(selectionHeight: selectionHeight, scale: scale)
        let maximumRecommendedStep = max(threshold, selectionHeight * scale * Self.maximumCaptureStepRatio)
        return max(0, min(offset, maximumRecommendedStep))
    }
}
