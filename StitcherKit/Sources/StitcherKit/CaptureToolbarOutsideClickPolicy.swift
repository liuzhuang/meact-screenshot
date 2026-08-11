import CoreGraphics

/// 工具栏外点击结束整次截屏，工具栏内点击则交给按钮处理，避免全局监听抢走首击。
public enum CaptureToolbarOutsideClickPolicy {
    public enum Action: Equatable {
        case keepToolbar
        case dismissCapture
    }

    /// 依据全局点击点是否落在工具栏 frame 内决定保留工具栏还是取消截屏。
    public static func action(toolbarFrame: CGRect, clickLocation: CGPoint) -> Action {
        toolbarFrame.contains(clickLocation) ? .keepToolbar : .dismissCapture
    }
}
