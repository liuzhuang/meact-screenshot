/// 自动候选的确认来源会决定是否保留一次人工调整机会。
public enum AutoRegionConfirmationSource: Sendable {
    case pointer
    case keyboardShortcut
}

public enum AutoRegionConfirmationAction: Equatable, Sendable {
    case adjustSelection
    case completeCapture
}

/// 鼠标确认先进入可调整选区，键盘快捷键则按用户的快速确认意图直接完成截屏。
public enum AutoRegionConfirmationPolicy {
    /// 把确认输入映射为下一步动作，不读取 UI 状态，保证快捷键和鼠标路径可独立测试。
    public static func action(
        for source: AutoRegionConfirmationSource
    ) -> AutoRegionConfirmationAction {
        switch source {
        case .pointer:
            return .adjustSelection
        case .keyboardShortcut:
            return .completeCapture
        }
    }
}
