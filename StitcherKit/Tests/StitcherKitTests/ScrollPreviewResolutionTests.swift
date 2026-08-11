import XCTest
@testable import StitcherKit

/// 固定 320 逻辑点预览在 1x/2x 屏幕上的像素宽度，并验证无效倍率安全回退到 1x。
final class ScrollPreviewResolutionTests: XCTestCase {
    /// 320 逻辑点在 1x 与 2x 屏幕分别对应 320 和 640 像素。
    func testMaximumPixelWidthMatchesBackingScaleFactor() {
        XCTAssertEqual(ScrollPreviewResolution.maximumPixelWidth(backingScaleFactor: 1), 320)
        XCTAssertEqual(ScrollPreviewResolution.maximumPixelWidth(backingScaleFactor: 2), 640)
    }

    /// 零倍率等无效输入按 1x 返回安全像素宽度。
    func testMaximumPixelWidthFallsBackToOneXForInvalidScale() {
        XCTAssertEqual(ScrollPreviewResolution.maximumPixelWidth(backingScaleFactor: 0), 320)
    }
}
