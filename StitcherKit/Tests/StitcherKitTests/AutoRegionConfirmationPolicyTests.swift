import XCTest
@testable import StitcherKit

/// 防止鼠标确认和快捷键确认被合并成同一路径，丢失鼠标后的人工微调机会。
final class AutoRegionConfirmationPolicyTests: XCTestCase {
    /// 快捷键确认表达快速完成意图，不应再进入选区调整。
    func testKeyboardShortcutCompletesCaptureImmediately() {
        XCTAssertEqual(
            AutoRegionConfirmationPolicy.action(for: .keyboardShortcut),
            .completeCapture
        )
    }

    /// 鼠标点击候选后必须保留拖动和缩放机会。
    func testPointerConfirmationKeepsSelectionAdjustable() {
        XCTAssertEqual(
            AutoRegionConfirmationPolicy.action(for: .pointer),
            .adjustSelection
        )
    }
}
