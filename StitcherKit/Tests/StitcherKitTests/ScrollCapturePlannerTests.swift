import XCTest
@testable import StitcherKit

/// 覆盖滚轮点数累计、倍率换算、单步上限、反向回退和结束尾帧的突降保护开关。
final class ScrollCapturePlannerTests: XCTestCase {
    /// 多次滚动累计过阈值后生成请求，位移仍受单步 55% 上限限制。
    func testScrollAccumulationTriggersCappedCaptureRequest() {
        var planner = ScrollCapturePlanner()

        XCTAssertNil(planner.recordScroll(deltaYPoints: -100, hasPreciseScrollingDeltas: true, selectionHeight: 500, scale: 2))

        let request = planner.recordScroll(deltaYPoints: -500, hasPreciseScrollingDeltas: true, selectionHeight: 500, scale: 2)

        XCTAssertEqual(request?.physicalOffset, 550)
        XCTAssertEqual(request?.applySuddenDropProtection, true)
    }

    /// 反向滚动最多撤销未消费部分，不能让累计量退到已捕获水位之前。
    func testUpwardScrollDoesNotMoveBeforeLastCapturedOffset() {
        var planner = ScrollCapturePlanner()
        _ = planner.recordScroll(deltaYPoints: -600, hasPreciseScrollingDeltas: true, selectionHeight: 500, scale: 2)
        planner.markCaptured(consumedOffset: 400)

        XCTAssertNil(planner.recordScroll(deltaYPoints: 1000, hasPreciseScrollingDeltas: true, selectionHeight: 500, scale: 2))
        XCTAssertEqual(planner.totalScrollDeltaY, 400)
    }

    /// 固定单步上限为选区高度 55%，确保相邻帧保留可匹配重叠。
    func testScrollCapturePlanner_UsesConservativeMaximumStepRatio() {
        let threshold = max(32, CGFloat(500 * 2 * 0.38))
        let expectedMaximum = max(threshold, CGFloat(500 * 2 * ScrollCapturePlanner.maximumCaptureStepRatio))
        XCTAssertEqual(expectedMaximum, 550, accuracy: 0.001)
    }

    /// 尾帧使用剩余真实位移，并明确关闭突降保护。
    func testTailCaptureUsesRemainingDeltaWithoutSuddenDropProtection() {
        var planner = ScrollCapturePlanner()
        _ = planner.recordScroll(deltaYPoints: -115, hasPreciseScrollingDeltas: true, selectionHeight: 500, scale: 2)
        planner.markCaptured(consumedOffset: 220)

        let request = planner.tailCaptureRequest(selectionHeight: 500, scale: 2)

        XCTAssertEqual(request?.physicalOffset, 10)
        XCTAssertEqual(request?.applySuddenDropProtection, false)
    }
}
