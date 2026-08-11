import CoreGraphics
import Foundation

/// ScreenCaptureKit 回调产生的完整显示帧；序列号用于区分滚动后是否真的收到新画面。
public struct ScrollStreamFrame: Equatable {
    public let sequenceNumber: Int
    public let image: CGImage
    public let capturedAt: TimeInterval

    public init(sequenceNumber: Int, image: CGImage, capturedAt: TimeInterval) {
        self.sequenceNumber = sequenceNumber
        self.image = image
        self.capturedAt = capturedAt
    }

    /// 图片按对象身份比较，避免测试相等性时扫描整帧像素。
    public static func == (lhs: ScrollStreamFrame, rhs: ScrollStreamFrame) -> Bool {
        lhs.sequenceNumber == rhs.sequenceNumber
            && lhs.capturedAt == rhs.capturedAt
            && lhs.image === rhs.image
    }
}

public enum ScrollCaptureFrameSourceKind: String, Equatable, Sendable {
    case stream
    case stillFallback
}

/// 有界 latest-frame ring：流回调快速写入，提交侧只取比上次提交更新的帧，并单调推进已提交序列号。
public final class ScrollCaptureFrameRing {
    private let capacity: Int
    public private(set) var frames: [ScrollStreamFrame] = []
    public private(set) var lastCommittedSequenceNumber: Int?

    public init(capacity: Int = 8) {
        self.capacity = max(1, capacity)
    }

    public var latest: ScrollStreamFrame? {
        frames.last
    }

    @discardableResult
    /// 追加最新帧并从头裁掉超出容量的旧帧，返回值便于调用方继续使用同一实例。
    public func append(_ frame: ScrollStreamFrame) -> ScrollStreamFrame {
        frames.append(frame)
        if frames.count > capacity {
            frames.removeFirst(frames.count - capacity)
        }
        return frame
    }

    /// 返回严格晚于给定序列的最新帧；没有新画面时返回 `nil`。
    public func latestFrame(after sequenceNumber: Int?) -> ScrollStreamFrame? {
        guard let sequenceNumber else { return latest }
        return frames.last { $0.sequenceNumber > sequenceNumber }
    }

    /// 仅接受更大的提交序列，防止异步任务乱序导致进度回退。
    public func markCommitted(sequenceNumber: Int?) {
        guard let sequenceNumber else { return }
        lastCommittedSequenceNumber = max(lastCommittedSequenceNumber ?? sequenceNumber, sequenceNumber)
    }

    /// 清空缓存和提交水位，为下一次长截屏会话重新接收序列。
    public func reset() {
        frames.removeAll()
        lastCommittedSequenceNumber = nil
    }
}
