import CoreGraphics
import XCTest
@testable import StitcherKit

/// 固定离线指标的单位和边界：选区按逻辑点比较四边，接缝按物理像素限制误差。
final class CaptureQualityMetricsTests: XCTestCase {
    /// 高 IoU 但截掉真值边缘的候选仍不能通过完整包围检查。
    func testRegionPassRequiresIoUAndCompleteExpectedBounds() {
        let expected = CGRect(x: 10, y: 10, width: 100, height: 100)
        let truncated = CGRect(x: 15, y: 10, width: 95, height: 100)

        XCTAssertEqual(CaptureQualityMetrics.intersectionOverUnion(truncated, expected), 0.95, accuracy: 0.0001)
        XCTAssertFalse(CaptureQualityMetrics.containsExpectedBounds(truncated, expected, tolerance: 1))
        XCTAssertTrue(CaptureQualityMetrics.containsExpectedBounds(expected, expected, tolerance: 1))
    }

    /// 接缝恰好一像素通过，超过一像素立即失败。
    func testSeamPassAllowsAtMostOnePhysicalPixelOfError() {
        XCTAssertTrue(CaptureQualityMetrics.isSeamCorrect(actual: 639, expected: 640))
        XCTAssertTrue(CaptureQualityMetrics.isSeamCorrect(actual: 641, expected: 640))
        XCTAssertFalse(CaptureQualityMetrics.isSeamCorrect(actual: 642, expected: 640))
    }

    /// 自动选区四边误差边界固定为八个逻辑点。
    func testUsableRegionMatchAllowsAtMostEightLogicalPointsOfEdgeError() {
        let expected = CGRect(x: 100, y: 200, width: 300, height: 400)
        let within = CGRect(x: 108, y: 192, width: 300, height: 400)
        let outside = CGRect(x: 109, y: 200, width: 300, height: 400)

        XCTAssertTrue(CaptureQualityMetrics.matchesUsableRegion(within, expected: expected))
        XCTAssertFalse(CaptureQualityMetrics.matchesUsableRegion(outside, expected: expected))
        XCTAssertEqual(CaptureQualityMetrics.maxEdgeError(within, expected: expected), 8, accuracy: 0.001)
        XCTAssertEqual(CaptureQualityMetrics.maxEdgeError(outside, expected: expected), 9, accuracy: 0.001)
    }
}
