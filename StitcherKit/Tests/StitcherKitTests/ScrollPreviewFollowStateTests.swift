import XCTest
@testable import StitcherKit

/// 预览只在接受帧数增加时跟随到底部，并在新会话 reset 后允许第一帧再次触发。
final class ScrollPreviewFollowStateTests: XCTestCase {
    /// 同一帧数重复渲染不触发跟随，严格增加时只触发一次。
    func testRequestsScrollOnlyWhenFrameCountIncreases() {
        var state = ScrollPreviewFollowState()

        XCTAssertFalse(state.shouldScroll(frameCount: 0))
        XCTAssertTrue(state.shouldScroll(frameCount: 1))
        XCTAssertFalse(state.shouldScroll(frameCount: 1))
        XCTAssertTrue(state.shouldScroll(frameCount: 2))
    }

    /// reset 后下一会话第一帧重新具备触发预览跟随资格。
    func testResetAllowsFirstFrameOfNextSessionToScroll() {
        var state = ScrollPreviewFollowState()
        XCTAssertTrue(state.shouldScroll(frameCount: 1))

        state.reset()

        XCTAssertFalse(state.shouldScroll(frameCount: 0))
        XCTAssertTrue(state.shouldScroll(frameCount: 1))
    }
}
