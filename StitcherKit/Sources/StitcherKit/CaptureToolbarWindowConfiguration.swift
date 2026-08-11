import AppKit

/// 可成为 key window 的无边框面板，保证 SwiftUI 工具栏按钮第一次点击即可收到事件。
public final class CaptureToolbarPanel: NSPanel {
    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { false }
}

/// 构造高于 `.screenSaver` 截屏遮罩的工具栏；窗口层级必须在 `isFloatingPanel` 之后设置。
public enum CaptureToolbarWindowConfiguration {
    /// 按正确顺序配置可交互浮层，最后恢复会被 `isFloatingPanel` 重置的窗口层级。
    public static func makePanel() -> NSPanel {
        let panel = CaptureToolbarPanel(
            contentRect: .zero,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.worksWhenModal = true
        panel.isFloatingPanel = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        // isFloatingPanel 会把现有层级重置为 .floating，窗口层级必须最后设置。
        panel.level = .screenSaver + 1
        return panel
    }
}
