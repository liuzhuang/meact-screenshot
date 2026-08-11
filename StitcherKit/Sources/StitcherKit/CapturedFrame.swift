import AppKit

/// 一帧截图及其相对上一帧的位移证据；`offset` 是视觉确认值，`physicalOffset` 是采集滚动先验，单位均为物理像素。
/// 第一帧两个位移均为 0；最终全分辨率合成只消费已经确认的 `offset`。
public struct CapturedFrame: Identifiable {
    /// 唯一标识符（供 SwiftUI ForEach 使用）
    public let id: UUID
    public let image: NSImage
    /// 相对于上一帧的向下滚动距离（物理像素），第一帧为 0
    public let offset: Double
    /// 采集时送入拼接器的原始滚动量，用于独立离线评测。
    public let physicalOffset: Double
    /// 是否允许对该帧应用“位移突降保护”
    public let allowsOffsetStabilization: Bool

    public init(
        image: NSImage,
        offset: Double,
        physicalOffset: Double? = nil,
        allowsOffsetStabilization: Bool = true
    ) {
        self.id = UUID()
        self.image = image
        self.offset = offset
        self.physicalOffset = physicalOffset ?? offset
        self.allowsOffsetStabilization = allowsOffsetStabilization
    }
}
