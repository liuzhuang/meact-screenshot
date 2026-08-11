import AppKit

/// 拒帧原因区分“没有重叠”“多解”和“只能相信滚动量”，便于运行时提示与离线诊断定位不同失败层。
public enum IncrementalStitchRejectReason: Equatable, Sendable {
    case insufficientOverlap
    case ambiguous
    case physicalOnlyFallback
    case dimensionMismatch
    case imageConversionFailed
}

/// 只有 `accepted` 帧才可推进拼接预览、提交序列号并进入最终合成帧集。
public enum IncrementalStitchOutcome {
    case accepted(IncrementalStitchResult)
    case rejected(IncrementalStitchRejectReason)
}

public struct IncrementalStitchResult {
    public let resolvedOffset: Double
    public let previewImage: NSImage

    public init(resolvedOffset: Double, previewImage: NSImage) {
        self.resolvedOffset = resolvedOffset
        self.previewImage = previewImage
    }
}
