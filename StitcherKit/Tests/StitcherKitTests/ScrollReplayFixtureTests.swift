import AppKit
import XCTest
@testable import StitcherKit

/// 使用固定手工式回放夹具约束 `stitchResolved` 严格按记录位移恢复预期物理像素高度。
final class ScrollReplayFixtureTests: XCTestCase {
    /// bundled 手工式滚动 case 按记录位移合成后必须达到声明的物理像素高度。
    func testBundledManualLikeReplayCaseStitchesToExpectedHeight() throws {
        let fixture = try ScrollReplayFixtureCase.load(named: "test-scroll-replay")
        let frames = try fixture.loadFrames()

        XCTAssertGreaterThan(frames.count, 2)

        let image = try XCTUnwrap(
            ImageStitcher.shared.stitchResolved(frames: frames, scale: fixture.scale)
        )
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))

        XCTAssertEqual(bitmap.pixelsWide, fixture.expectedPixelWidth)
        XCTAssertEqual(bitmap.pixelsHigh, fixture.expectedPixelHeight, accuracy: fixture.heightTolerance)
    }
}
